package lanternledger

import "time"

// Weekly lantern seasons: the economy layer that turns the guestbook
// into a recurring game. Every ISO week is a season. Tips an entry
// receives during a season count toward that season's leaderboard;
// when the week rolls over, the season is archived on-chain with its
// winning lantern (most-tipped entry), its author, and the totals.
// Authors keep every tip immediately — seasons add status and a
// reason to come back next week, never custody.

const seasonSeconds = 7 * 24 * 60 * 60 // one week

// SeasonScore is one entry's tip total inside one season.
type SeasonScore struct {
	season   int
	entryID  int
	tips     int64 // ugnot
	tipCount int
}

// SeasonArchive is the permanent record of a finished season.
type SeasonArchive struct {
	season     int
	winnerID   int // -1 when nobody was tipped that season
	winnerName string
	winnerAddr address
	winnerTips int64
	totalTips  int64
	tipCount   int
	entriesLit int
}

var (
	seasonScores   []SeasonScore
	seasonArchive  []SeasonArchive
	lastSeenSeason int // season of the most recent Sign/Tip; 0 = none yet
)

// seasonOf maps a unix timestamp to its season id (weeks since epoch).
func seasonOf(unix int64) int { return int(unix / seasonSeconds) }

// seasonStart returns the unix time a season begins.
func seasonStart(season int) int64 { return int64(season) * seasonSeconds }

// CurrentSeason returns the season id for the current block time.
func CurrentSeason() int { return seasonOf(time.Now().Unix()) }

// SeasonEndsAt returns when the current season ends (unix seconds).
func SeasonEndsAt() int64 { return seasonStart(CurrentSeason() + 1) }

// ArchivedSeasons returns how many finished seasons are on record.
func ArchivedSeasons() int { return len(seasonArchive) }

// closeSeasonsUpTo archives every season before current that has not
// been archived yet. Called lazily from Sign/Tip so no keeper or cron
// is needed: the first visitor of a new week closes the old one.
func closeSeasonsUpTo(current int) {
	if lastSeenSeason == 0 {
		lastSeenSeason = current
		return
	}
	for s := lastSeenSeason; s < current; s++ {
		seasonArchive = append(seasonArchive, archiveSeason(s))
	}
	if current > lastSeenSeason {
		lastSeenSeason = current
	}
}

// archiveSeason computes the permanent record for one finished season.
func archiveSeason(season int) SeasonArchive {
	arch := SeasonArchive{season: season, winnerID: -1}
	for _, e := range entries {
		if e.season == season {
			arch.entriesLit++
		}
	}
	for _, sc := range seasonScores {
		if sc.season != season {
			continue
		}
		arch.totalTips += sc.tips
		arch.tipCount += sc.tipCount
		if sc.tips > arch.winnerTips {
			arch.winnerTips = sc.tips
			arch.winnerID = sc.entryID
		}
	}
	if arch.winnerID >= 0 {
		w := entries[arch.winnerID]
		arch.winnerName = w.name
		arch.winnerAddr = w.author
	}
	return arch
}

// recordSeasonTip adds a tip to the entry's score for this season.
func recordSeasonTip(season int, entryID int, amount int64) {
	for i := range seasonScores {
		if seasonScores[i].season == season && seasonScores[i].entryID == entryID {
			seasonScores[i].tips += amount
			seasonScores[i].tipCount++
			return
		}
	}
	seasonScores = append(seasonScores, SeasonScore{
		season: season, entryID: entryID, tips: amount, tipCount: 1,
	})
}

// seasonLeaderboard returns entry ids ranked by tips received in the
// given season, best first. Only entries tipped that season appear.
func seasonLeaderboard(season int) []SeasonScore {
	var board []SeasonScore
	for _, sc := range seasonScores {
		if sc.season == season && sc.tips > 0 {
			board = append(board, sc)
		}
	}
	for i := 1; i < len(board); i++ {
		for j := i; j > 0 && board[j].tips > board[j-1].tips; j-- {
			board[j], board[j-1] = board[j-1], board[j]
		}
	}
	return board
}

// SeasonTips returns total ugnot tipped during a season.
func SeasonTips(season int) int64 {
	var total int64
	for _, sc := range seasonScores {
		if sc.season == season {
			total += sc.tips
		}
	}
	return total
}
