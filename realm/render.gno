package lanternledger

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves Lantern Ledger as Markdown for gnoweb — the realm is
// its own landing page, no frontend or server needed:
//
//	Render("")          landing: pitch, stats, season, how to play
//	Render("season")    this week's leaderboard + countdown
//	Render("seasons")   archive of finished seasons and winners
//	Render("top")       all-time most-tipped leaderboard
//	Render("<id>")      a single entry with its recent tips
func Render(path string) string {
	switch path {
	case "":
		return renderHome()
	case "season":
		return renderSeason()
	case "seasons":
		return renderSeasons()
	case "top":
		return renderTop()
	default:
		id, err := strconv.Atoi(path)
		if err != nil || id < 0 || id >= len(entries) {
			return "# Lantern Ledger\n\nNo such page. Try the home page, `season`, `seasons`, or `top`.\n"
		}
		return renderEntry(id)
	}
}

func renderHome() string {
	var b strings.Builder
	season := CurrentSeason()
	board := seasonLeaderboard(season)

	// Hero: one-sentence pitch + live proof.
	b.WriteString("# 🏮 Lantern Ledger\n\n")
	b.WriteString("**The guestbook where tips pay the author, not the keeper — " +
		"with a new lantern season every week.**\n\n")
	b.WriteString("Sign your name to light a lantern. Tip any lantern you like and " +
		"the GNOT lands in its author's wallet in the same transaction; this realm " +
		"never custodies a single ugnot. Every week the most-tipped lantern wins " +
		"the season and is archived on-chain forever.\n\n")

	b.WriteString("| Lanterns lit | Tips sent | GNOT to authors | Seasons archived |\n")
	b.WriteString("|---|---|---|---|\n")
	b.WriteString(ufmt.Sprintf("| %d | %d | %s | %d |\n\n",
		len(entries), len(tips), formatGNOT(totalTips), len(seasonArchive)))

	// Current season status.
	b.WriteString(ufmt.Sprintf("## Season %d — ends %s UTC\n\n",
		season, time.Unix(SeasonEndsAt(), 0).Format("02 Jan 2006, 15:04")))
	if len(board) == 0 {
		b.WriteString("No tips yet this season. The first tip takes the lead — " +
			"light a lantern and invite your friends to tip it.\n\n")
	} else {
		lead := entries[board[0].entryID]
		b.WriteString(ufmt.Sprintf("Leading: **Lantern #%d — %s** with %s GNOT this season. "+
			"Full board on the `season` page; past winners on `seasons`.\n\n",
			board[0].entryID, escapeInline(lead.name), formatGNOT(board[0].tips)))
	}

	// How to play, with copy-paste commands.
	pkg := realmPath
	if pkg == "" {
		pkg = "gno.land/r/<deployer>/lanternledger"
	}
	b.WriteString("## How to play\n\n")
	b.WriteString("1. **Light a lantern** (free): call `Sign(name, message)` from the " +
		"Actions tab above, or:\n\n")
	b.WriteString(ufmt.Sprintf("```\ngnokey maketx call -pkgpath %q -func Sign "+
		"-args \"YourName\" -args \"Your message\" \\\n"+
		"  -gas-fee 2000ugnot -gas-wanted 2000000 <your-key>\n```\n\n", pkg))
	b.WriteString("2. **Tip a lantern you like**: call `TipEntry(id, note)` with ugnot " +
		"attached. The author is paid instantly; you cannot tip your own lantern.\n\n")
	b.WriteString(ufmt.Sprintf("```\ngnokey maketx call -pkgpath %q -func TipEntry "+
		"-args 0 -args \"Lovely lantern!\" \\\n"+
		"  -send 100000ugnot -gas-fee 2000ugnot -gas-wanted 2000000 <your-key>\n```\n\n", pkg))
	b.WriteString("3. **Win the week**: the most-tipped lantern when the season ends " +
		"is crowned in the permanent `seasons` archive. New season, clean board, " +
		"every Monday of chain time.\n\n")
	b.WriteString("---\n\n")

	if len(entries) == 0 {
		b.WriteString("## Latest lanterns\n\nNo lanterns yet. Be the first to sign — " +
			"lantern #0 is forever.\n")
		return b.String()
	}
	b.WriteString("## Latest lanterns\n\n")
	start := len(entries) - renderLatest
	if start < 0 {
		start = 0
	}
	for i := len(entries) - 1; i >= start; i-- {
		b.WriteString(entryString(i, entries[i]))
		b.WriteString("---\n\n")
	}
	return b.String()
}

func renderSeason() string {
	var b strings.Builder
	season := CurrentSeason()
	board := seasonLeaderboard(season)
	b.WriteString(ufmt.Sprintf("# Season %d leaderboard\n\n", season))
	b.WriteString(ufmt.Sprintf("Ends **%s UTC**. %s GNOT tipped this season across %d lantern(s). "+
		"The leader when the week rolls over is archived forever on the `seasons` page.\n\n",
		time.Unix(SeasonEndsAt(), 0).Format("02 Jan 2006, 15:04"),
		formatGNOT(SeasonTips(season)), len(board)))
	if len(board) == 0 {
		b.WriteString("No tips yet this season. Tip a lantern from the home page and take the lead.\n")
		return b.String()
	}
	for rank, sc := range board {
		if rank >= renderLatest {
			break
		}
		e := entries[sc.entryID]
		b.WriteString(ufmt.Sprintf("%d. **Lantern #%d — %s** · %s GNOT this season (%d tip(s)) · by %s\n",
			rank+1, sc.entryID, escapeInline(e.name), formatGNOT(sc.tips), sc.tipCount, e.author))
	}
	b.WriteString("\nTip the leader to extend the gap — or tip a rival and flip the board.\n")
	return b.String()
}

func renderSeasons() string {
	var b strings.Builder
	b.WriteString("# Season archive\n\n")
	b.WriteString("Every finished week, crowned on-chain. Seasons close lazily: " +
		"the first sign or tip of a new week archives the old one.\n\n")
	if len(seasonArchive) == 0 {
		b.WriteString("No finished seasons yet — the first crown lands when the current week ends.\n")
		return b.String()
	}
	for i := len(seasonArchive) - 1; i >= 0; i-- {
		a := seasonArchive[i]
		if a.winnerID < 0 {
			b.WriteString(ufmt.Sprintf("- **Season %d** (%s): quiet week — %d lantern(s) lit, no tips.\n",
				a.season, time.Unix(seasonStart(a.season), 0).Format("02 Jan 2006"), a.entriesLit))
			continue
		}
		b.WriteString(ufmt.Sprintf("- **Season %d** (%s): 👑 Lantern #%d — %s by %s · %s GNOT winning total · %s GNOT tipped overall (%d tip(s), %d lantern(s) lit)\n",
			a.season, time.Unix(seasonStart(a.season), 0).Format("02 Jan 2006"),
			a.winnerID, escapeInline(a.winnerName), a.winnerAddr,
			formatGNOT(a.winnerTips), formatGNOT(a.totalTips), a.tipCount, a.entriesLit))
	}
	return b.String()
}

func renderTop() string {
	var b strings.Builder
	b.WriteString("# Lantern Ledger — most tipped, all time\n\n")

	ids := make([]int, len(entries))
	for i := range entries {
		ids[i] = i
	}
	for i := 1; i < len(ids); i++ {
		for j := i; j > 0 && entries[ids[j]].tips > entries[ids[j-1]].tips; j-- {
			ids[j], ids[j-1] = ids[j-1], ids[j]
		}
	}

	shown := 0
	for _, id := range ids {
		if entries[id].tips == 0 || shown >= renderLatest {
			break
		}
		b.WriteString(entryString(id, entries[id]))
		b.WriteString("---\n\n")
		shown++
	}
	if shown == 0 {
		b.WriteString("No tips yet. Tip a lantern from the home page.\n")
	}
	return b.String()
}

func renderEntry(id int) string {
	var b strings.Builder
	b.WriteString(entryString(id, entries[id]))

	b.WriteString("## Recent tips\n\n")
	shown := 0
	for i := len(tips) - 1; i >= 0 && shown < renderLatest; i-- {
		t := tips[i]
		if t.entryID != id {
			continue
		}
		b.WriteString(ufmt.Sprintf("- **%s GNOT** from %s on %s\n",
			formatGNOT(t.amount), t.from, t.at.Format("02 Jan 2006, 15:04")))
		if t.note != "" {
			b.WriteString(sanitize.Block(t.note))
			b.WriteString("\n")
		}
		shown++
	}
	if shown == 0 {
		b.WriteString("No tips yet for this lantern.\n")
	}
	return b.String()
}
