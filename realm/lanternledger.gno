// Package lanternledger is Lantern Ledger: an on-chain guestbook for
// Gno.land where every signature lights a "lantern" and anyone can tip
// the author of a lantern in ugnot.
//
// How it works:
//   - Sign(name, message) appends a permanent guestbook entry.
//   - TipEntry(id, note) is payable: attach ugnot with -send and the
//     full amount is forwarded to that entry's author in the same
//     transaction. The realm never custodies tips.
//   - Render("") shows the latest lanterns, Render("top") the
//     most-tipped leaderboard, Render("<id>") a single entry.
//
// Payment safety follows the official Gno guidance: a payable function
// must pair the cur.Previous().IsUserCall() guard with the
// unsafe.OriginSend() amount check. OriginSend describes the coins
// attached to the original transaction; only for a direct user call
// (gnokey maketx call) are those coins guaranteed to have landed at
// this realm's address. An intermediate realm or a maketx run script
// could consume the envelope first, so both are refused.
package lanternledger

import (
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	// Denom is the only coin this realm accepts.
	// 1 GNOT = 1_000_000 ugnot.
	Denom = "ugnot"

	maxNameLen    = 32  // bytes, after trimming
	maxMessageLen = 280 // bytes, after trimming
	maxNoteLen    = 140 // bytes, after trimming

	// signCooldownSeconds is the minimum gap between two entries
	// from the same address. It keeps one wallet from flooding the
	// ledger while staying invisible to normal visitors.
	signCooldownSeconds = 60

	// renderLatest caps how many entries the home page lists.
	renderLatest = 20
)

// Entry is one guestbook signature ("lantern").
type Entry struct {
	name      string
	message   string
	author    address
	createdAt time.Time
	season    int   // season the lantern was lit in
	tips      int64 // ugnot received, all time
	tipCount  int
}

// Tip is one recorded tip to an entry author.
type Tip struct {
	entryID int
	from    address
	amount  int64 // ugnot
	note    string
	at      time.Time
}

// Realm state. Top-level variables persist across transactions.
var (
	entries   []*Entry
	tips      []*Tip
	totalTips int64 // ugnot forwarded to authors, all time

	realmAddr address
	realmPath string
)

func init(cur realm) {
	realmAddr = cur.Address()
	realmPath = cur.PkgPath()
}

// Sign lights a new lantern: it appends a guestbook entry signed by the
// calling wallet and returns the entry id.
//
// Sign is free and takes no coins; attaching ugnot is refused so coins
// can never get stranded in the realm by mistake. Use TipEntry to tip.
func Sign(cur realm, name string, message string) int {
	if !cur.Previous().IsUserCall() {
		panic("lanternledger: sign with a direct user call (gnokey maketx call)")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("lanternledger: Sign takes no coins; use TipEntry to tip an entry")
	}

	name = strings.TrimSpace(name)
	message = strings.TrimSpace(message)
	if !validText(name, maxNameLen) {
		panic("lanternledger: name must be 1-32 characters")
	}
	if !validText(message, maxMessageLen) {
		panic("lanternledger: message must be 1-280 characters")
	}

	author := cur.Previous().Address()
	now := time.Now()
	closeSeasonsUpTo(seasonOf(now.Unix()))
	if !canSign(author, now.Unix()) {
		panic("lanternledger: one entry per minute per wallet, please wait")
	}

	entries = append(entries, &Entry{
		name:      name,
		message:   message,
		author:    author,
		createdAt: now,
		season:    seasonOf(now.Unix()),
	})
	return len(entries) - 1
}

// TipEntry tips the author of entry id. Attach the tip to the call:
//
//	gnokey maketx call -pkgpath <realm> -func TipEntry -args <id> -args "nice lantern" \
//	  -send 100000ugnot -gas-fee 2000ugnot -gas-wanted 2000000 \
//	  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>
//
// The full amount is forwarded to the author in the same transaction;
// the realm keeps nothing. Returns the tipped amount in ugnot.
func TipEntry(cur realm, id int, note string) int64 {
	// Keep these two checks together: the direct-user-call guard proves
	// the OriginSend envelope landed at this realm, the amount check
	// proves it carries a valid ugnot tip.
	if !cur.Previous().IsUserCall() {
		panic("lanternledger: tip with a direct user call (gnokey maketx call)")
	}
	amount := sentUgnot()

	entry := mustEntry(id)
	from := cur.Previous().Address()
	if from == entry.author {
		panic("lanternledger: you cannot tip your own lantern")
	}

	note = strings.TrimSpace(note)
	if len(note) > maxNoteLen {
		panic("lanternledger: note must be at most 140 characters")
	}

	// Effects first, then move the money. If SendCoins panics the whole
	// transaction reverts, including these writes.
	now := time.Now()
	closeSeasonsUpTo(seasonOf(now.Unix()))
	entry.tips += amount
	entry.tipCount++
	totalTips += amount
	recordSeasonTip(seasonOf(now.Unix()), id, amount)
	tips = append(tips, &Tip{
		entryID: id,
		from:    from,
		amount:  amount,
		note:    note,
		at:      now,
	})

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), entry.author, chain.NewCoins(chain.NewCoin(Denom, amount)))
	return amount
}

// EntryCount returns how many lanterns have been lit.
func EntryCount() int { return len(entries) }

// TipCount returns how many tips have been sent, all time.
func TipCount() int { return len(tips) }

// TotalTips returns the total ugnot forwarded to authors, all time.
func TotalTips() int64 { return totalTips }

// EntryTips returns the ugnot entry id has received, all time.
func EntryTips(id int) int64 { return mustEntry(id).tips }

// RealmBalance returns ugnot currently sitting at the realm address.
// Tips are forwarded immediately, so this should normally be zero; a
// non-zero value means someone sent coins to the realm directly.
func RealmBalance() int64 {
	if realmAddr == address("") {
		return 0
	}
	return banker.NewReadonlyBanker().GetCoin(realmAddr, Denom)
}

// mustEntry returns entry id or panics.
func mustEntry(id int) *Entry {
	if id < 0 || id >= len(entries) {
		panic("lanternledger: no such entry")
	}
	return entries[id]
}

// sentUgnot validates the transaction envelope and returns the ugnot
// amount. Any other denom, or no coins at all, is refused.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	for _, coin := range sent {
		if coin.Denom != Denom {
			panic("lanternledger: only ugnot tips are accepted")
		}
	}
	amount := sent.AmountOf(Denom)
	if amount <= 0 {
		panic("lanternledger: attach ugnot to the call: -send <amount>ugnot")
	}
	return amount
}

// validText reports whether s is non-empty and within maxLen bytes.
func validText(s string, maxLen int) bool {
	return len(s) > 0 && len(s) <= maxLen
}

// canSign reports whether author may sign at unix time now, enforcing
// the per-wallet cooldown against their most recent entry.
func canSign(author address, now int64) bool {
	for i := len(entries) - 1; i >= 0; i-- {
		if entries[i].author == author {
			return now-entries[i].createdAt.Unix() >= signCooldownSeconds
		}
	}
	return true
}

// formatGNOT renders an ugnot amount as a decimal GNOT string,
// e.g. 1500000 -> "1.5", 100000 -> "0.1", 42 -> "0.000042".
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fracStr := strconv.FormatInt(frac+1_000_000, 10)[1:] // zero-pad to 6
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

// escapeInline neutralises Markdown control characters in short inline
// text (names), so a name cannot inject links or headings into Render.
func escapeInline(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|':
			b.WriteByte('\\')
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// entryString renders one entry as Markdown.
func entryString(id int, e *Entry) string {
	out := ufmt.Sprintf("#### Lantern #%d — %s\n\n", id, escapeInline(e.name))
	out += sanitize.Block(e.message)
	out += ufmt.Sprintf("\n_by %s on %s · %s GNOT from %d tip(s)_\n\n",
		e.author, e.createdAt.Format("02 Jan 2006, 15:04"), formatGNOT(e.tips), e.tipCount)
	return out
}
