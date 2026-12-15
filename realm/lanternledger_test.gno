package lanternledger

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/nt/testutils/v0"
)

// testPkgPath must match gnomod.toml: the realm address derives from it.
// Update both together when the deployer namespace is known.
const testPkgPath = "gno.land/r/example/lanternledger"

// resetState wipes realm state so tests never depend on run order.
func resetState() {
	entries = nil
	tips = nil
	totalTips = 0
	seasonScores = nil
	seasonArchive = nil
	lastSeenSeason = 0
	testing.SetOriginSend(nil)
}

// Note: testing.SetRealm is frame-scoped, so every test sets its caller
// directly in the test body, never through a helper.

func TestSignAndRender(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := Sign(cross(cur), "Alice", "First lantern in the tavern!")
	if id != 0 {
		t.Fatalf("expected first entry id 0, got %d", id)
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	Sign(cross(cur), "Bob", "Greetings from Bob.")

	if EntryCount() != 2 {
		t.Fatalf("expected 2 entries, got %d", EntryCount())
	}
	home := Render("")
	for _, want := range []string{"Lantern Ledger", "Alice", "First lantern", "Bob", alice.String()} {
		if !strings.Contains(home, want) {
			t.Fatalf("home render missing %q", want)
		}
	}
	if !strings.Contains(Render("0"), "First lantern") {
		t.Fatal("entry page missing message")
	}
	if !strings.Contains(Render("top"), "No tips yet") {
		t.Fatal("top page should report no tips before any tip")
	}
	if !strings.Contains(Render("99"), "No such page") {
		t.Fatal("unknown entry should render not-found page")
	}
}

func TestTipForwardsToAuthor(cur realm, t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := Sign(cross(cur), "Alice", "Tip me if you like this lantern.")

	// Simulate a MsgCall with -send 100000ugnot: the envelope reports
	// the coins and the realm balance is credited, as on chain.
	coins := chain.NewCoins(chain.NewCoin(Denom, 100_000))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), coins)
	testing.SetOriginSend(coins)
	testing.SetRealm(testing.NewUserRealm(bob))
	got := TipEntry(cross(cur), id, "Lovely lantern!")

	if got != 100_000 {
		t.Fatalf("expected tip of 100000 ugnot, got %d", got)
	}
	if EntryTips(id) != 100_000 || TotalTips() != 100_000 || TipCount() != 1 {
		t.Fatal("tip accounting wrong after TipEntry")
	}
	// The author received the full amount; the realm kept nothing.
	if bal := banker.NewReadonlyBanker().GetCoin(alice, Denom); bal != 100_000 {
		t.Fatalf("expected author balance 100000 ugnot, got %d", bal)
	}
	if !strings.Contains(Render("top"), "Alice") {
		t.Fatal("leaderboard missing tipped entry")
	}
	if !strings.Contains(Render("0"), "Lovely lantern!") {
		t.Fatal("entry page missing tip note")
	}
}

func TestValidationAndCooldown(t *testing.T) {
	resetState()
	if validText("", maxNameLen) || validText(strings.Repeat("x", maxNameLen+1), maxNameLen) {
		t.Fatal("validText accepted empty or over-long text")
	}
	if !validText("ok", maxNameLen) {
		t.Fatal("validText rejected valid text")
	}

	alice := testutils.TestAddress("alice")
	if !canSign(alice, 1_000) {
		t.Fatal("first-time signer should be allowed")
	}
	entries = append(entries, &Entry{author: alice})
	base := entries[0].createdAt.Unix()
	if canSign(alice, base+signCooldownSeconds-1) {
		t.Fatal("cooldown not enforced inside the window")
	}
	if !canSign(alice, base+signCooldownSeconds) {
		t.Fatal("signer should be allowed again after cooldown")
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		ugnot int64
		want  string
	}{
		{0, "0"},
		{42, "0.000042"},
		{100_000, "0.1"},
		{1_500_000, "1.5"},
		{2_000_000, "2"},
		{1_234_567, "1.234567"},
	}
	for _, c := range cases {
		if got := formatGNOT(c.ugnot); got != c.want {
			t.Fatalf("formatGNOT(%d) = %q, want %q", c.ugnot, got, c.want)
		}
	}
	if escapeInline("a*b[c]") != "a\\*b\\[c\\]" {
		t.Fatal("escapeInline did not neutralise markdown")
	}
}

func TestSeasonMathAndLeaderboard(t *testing.T) {
	resetState()
	if seasonOf(0) != 0 || seasonOf(seasonSeconds-1) != 0 || seasonOf(seasonSeconds) != 1 {
		t.Fatal("seasonOf week boundary wrong")
	}
	if seasonStart(3) != 3*seasonSeconds {
		t.Fatal("seasonStart wrong")
	}

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	entries = append(entries,
		&Entry{name: "Alice", author: alice, season: 10},
		&Entry{name: "Bob", author: bob, season: 10},
	)
	recordSeasonTip(10, 0, 50_000)
	recordSeasonTip(10, 1, 80_000)
	recordSeasonTip(10, 0, 40_000) // Alice total 90k, takes the lead
	recordSeasonTip(11, 1, 999_000)

	board := seasonLeaderboard(10)
	if len(board) != 2 || board[0].entryID != 0 || board[0].tips != 90_000 || board[0].tipCount != 2 {
		t.Fatalf("season 10 leaderboard wrong: %+v", board)
	}
	if SeasonTips(10) != 170_000 || SeasonTips(11) != 999_000 {
		t.Fatal("SeasonTips totals wrong")
	}
}

func TestSeasonArchiveOnRollover(t *testing.T) {
	resetState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	entries = append(entries,
		&Entry{name: "Alice", author: alice, season: 10},
		&Entry{name: "Bob", author: bob, season: 10},
	)
	recordSeasonTip(10, 1, 80_000)
	recordSeasonTip(10, 0, 30_000)

	closeSeasonsUpTo(10) // first sighting: sets baseline, archives nothing
	if ArchivedSeasons() != 0 {
		t.Fatal("baseline close should archive nothing")
	}
	closeSeasonsUpTo(12) // week 11 skipped entirely: archive 10 and quiet 11
	if ArchivedSeasons() != 2 {
		t.Fatalf("expected 2 archived seasons, got %d", ArchivedSeasons())
	}
	a := seasonArchive[0]
	if a.season != 10 || a.winnerID != 1 || a.winnerName != "Bob" ||
		a.winnerTips != 80_000 || a.totalTips != 110_000 || a.tipCount != 2 || a.entriesLit != 2 {
		t.Fatalf("season 10 archive wrong: %+v", a)
	}
	if seasonArchive[1].winnerID != -1 {
		t.Fatal("quiet season should have no winner")
	}
	closeSeasonsUpTo(12) // idempotent
	if ArchivedSeasons() != 2 {
		t.Fatal("archive duplicated on repeated close")
	}
	if !strings.Contains(renderSeasons(), "Bob") {
		t.Fatal("seasons render missing winner")
	}
}
