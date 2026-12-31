#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <substrate.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <malloc/malloc.h>
#import <ctype.h>
#import <string.h>
#import "engine.h"
#include "zephyr_book.h"
#import "maia.h"

// palette: charcoal panel, chess.com-style green accent
#define CH_ACCENT      [UIColor colorWithRed:0.20 green:0.78 blue:0.55 alpha:1.0]   // cool mint
#define CH_BG          [UIColor colorWithRed:0.06 green:0.07 blue:0.09 alpha:0.97]
#define CH_TILE        [UIColor colorWithWhite:1 alpha:0.06]
#define CH_TILE_BORDER [UIColor colorWithWhite:1 alpha:0.10]
#define CH_TEXT_DIM    [UIColor colorWithWhite:1 alpha:0.50]
#define CH_PANEL       [UIColor colorWithRed:0.09 green:0.10 blue:0.13 alpha:0.96]

#define PREF_ELO     @"ChessAssist_ELO"
#define PREF_ENABLED @"ChessAssist_Enabled"
#define PREF_SHOWN   @"ChessAssist_CreditShown"
#define PREF_CREDIT2 @"ChessAssist_CreditShown2"
#define PREF_WINPCT  @"ChessAssist_WinPct"
#define PREF_ARROWS  @"ChessAssist_ArrowCount"
#define PREF_ALPHA   @"ChessAssist_ArrowAlpha"
#define PREF_THICK   @"ChessAssist_ArrowThick"
#define PREF_EVALCLR @"ChessAssist_ArrowEvalColor"
#define PREF_QUALITY @"ChessAssist_TrackQuality"
#define PREF_EVALLBL @"ChessAssist_EvalLabels"
#define PREF_EVALBAR @"ChessAssist_EvalBar"
#define PREF_DEPTH  @"ChessAssist_Depth"
#define PREF_KAUTO  @"ChessAssist_MaiaAuto"
#define PREF_KBOOK  @"ChessAssist_BookAuto"
#define PREF_KREM   @"ChessAssist_AutoRematch"
#define PREF_AUTOHIDE @"ChessAssist_AutoHide"
#define PREF_HIDEARROWS @"ChessAssist_HideArrows"
static BOOL      gEnabled = YES;
static NSString *gLastFen = nil;
static NSString *gPendingFen = nil;
static BOOL      gFetching = NO;
static NSDate   *gLastFetch = nil;
static __weak id gOnlineGame = nil;
static NSDate   *gLoadTime = nil;
static NSInteger gMyColor = -1;
static double    gLastEval = 0;
static BOOL      gHasEval  = NO;
static int       gForcedFlip = -1;
static BOOL      gShowWinPct = NO;
static NSInteger gArrowCount = 1;
static BOOL gKAuto = NO;               // Maia Auto: plays the human-model pick, time-aware
static BOOL gKBook = YES;              // opening book: premove the first ~6 moves at ~1s
static BOOL gKAutoClockManaged = NO;   // last fetch used engine-native clock management
static int  gKIncMine = 0, gKIncOpp = 0;      // detected per-side increments (ms)
static double gKLastMine = -1, gKLastOpp = -1;
static double gKPeakMine = -1.0, gKPeakOpp = -1.0;   // highest clock seen per side = time-control estimate
static int  gKRecaptureSq = -1;               // square where the opponent just captured
static double gKPrevEvalUs = 999;             // our eval last turn (blunder detection)
static NSString *gKPrevTurnFen = nil;         // one-ply-back snapshot (opponent to move), from parseFEN
static NSString *gPrevBoardFEN = nil;         // internal: last parsed opponent-to-move FEN
static BOOL gKBlunderPunish = NO;             // opponent hung material - take after a human pause
static BOOL gKAutoRematch = NO;               // auto-tap the rematch button after the game ends
static BOOL gAutoHide = NO;                 // auto-hide arrows + eval after a short time
static BOOL gHideArrows = NO;               // user toggled hide of arrows/eval
static BOOL gKTempoBand = NO;                 // their clock bleeding (<25s): quick checks to steal tempo
static BOOL gKFastDrag = NO;                  // flag band: snap the drag gesture (few steps, quick end)
static double gKPunishDelay = 2.0;            // smart ~2s human reaction before punishing
static double gKSnapDelay = -1.0;             // one-shot exact tap delay (instant recapture)
static int gKOurMoveCount = 0;                // how many moves WE have played this game
static NSString *gLastEncoded = nil;          // last encoded position seen
static NSString *gLastEngineFEN = nil;        // last Swift-hook FEN seen
static NSString *gLastAutoPlayed = nil;      // fen of the last auto-played move
static CGFloat   gArrowAlpha = 0.7;
static CGFloat   gArrowThick = 1.0;
static BOOL      gArrowEvalColor = YES;
static BOOL      gTrackQuality = YES;
static NSString *gQualFen = nil;
static NSString *gLastQualDone = nil;
static double    gAccSum = 0;
static int       gAccCount = 0;
static NSString *gLastMoveQuality = nil;
static BOOL      gPuzzleCtx = NO;

enum { Q_BRILLIANT, Q_GREAT, Q_BOOK, Q_BEST, Q_EXCELLENT, Q_GOOD, Q_FORCED, Q_INACC, Q_MISS, Q_MISTAKE, Q_BLUNDER, Q_COUNT };
enum { PH_OPENING, PH_MIDDLEGAME, PH_ENDGAME, PH_COUNT };
static int    gQ[Q_COUNT] = {0};
static double gPhaseSum[PH_COUNT] = {0};
static int    gPhaseCnt[PH_COUNT] = {0};
static NSString *gQualBookMove = nil;    // book move at the graded position, if any
static BOOL gShowEvalLabels = YES;
static NSInteger gDepth = 2200;             // human-model Elo (800-2600)
static BOOL      gUseMaia = YES;           // Maia 23m (human-like ML) is THE engine
static NSString *gAnalyzeWaiting = nil;    // deferred accuracy eval (runs after the game search)
static NSMutableString *gUciSeq = nil;
static NSString *gPgnStartFen = nil;
static BOOL gShowEvalBar = YES;
static BOOL gBarHave = NO;
static double gBarWhiteEval = 0;
static BOOL gBarIsMate = NO;
static int gBarMateWhite = 0;
static BOOL gSkipNextTap = NO;

static NSMutableArray *gLog;
static NSString *gLogPath = nil;
static void dbg(NSString *msg) {
    if (!gLog) gLog = [NSMutableArray array];
    NSString *line = [NSString stringWithFormat:@"[%@] %@",
        [NSDateFormatter localizedStringFromDate:[NSDate date]
            dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle], msg];
    [gLog addObject:line];
    while (gLog.count > 200) [gLog removeObjectAtIndex:0];

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLogPath = [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject]
                    stringByAppendingPathComponent:@"chessassist.log"];
        [@"" writeToFile:gLogPath atomically:NO encoding:NSUTF8StringEncoding error:nil];
    });
    if (gLogPath) {
        FILE *fp = fopen(gLogPath.fileSystemRepresentation, "a");
        if (fp) { fputs([line UTF8String], fp); fputc('\n', fp); fclose(fp); }
    }
}

static void savePrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:gEnabled forKey:PREF_ENABLED];
    [d setBool:gShowWinPct forKey:PREF_WINPCT];
    [d setInteger:gArrowCount forKey:PREF_ARROWS];
    [d setDouble:gArrowAlpha forKey:PREF_ALPHA];
    [d setDouble:gArrowThick forKey:PREF_THICK];
    [d setBool:gArrowEvalColor forKey:PREF_EVALCLR];
    [d setBool:gTrackQuality forKey:PREF_QUALITY];
    [d setBool:gShowEvalLabels forKey:PREF_EVALLBL];
    [d setInteger:gDepth forKey:PREF_DEPTH];
    [d setBool:gKAuto forKey:PREF_KAUTO];
    [d setBool:gKBook forKey:PREF_KBOOK];
    [d setBool:gKAutoRematch forKey:PREF_KREM];
    [d setBool:gAutoHide forKey:PREF_AUTOHIDE];
    [d setBool:gHideArrows forKey:PREF_HIDEARROWS];
    [d setBool:gShowEvalBar forKey:PREF_EVALBAR];
    [d synchronize];
}
static void loadPrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:PREF_ENABLED]) gEnabled = [d boolForKey:PREF_ENABLED];
    if ([d objectForKey:PREF_WINPCT]) gShowWinPct = [d boolForKey:PREF_WINPCT];
    if ([d objectForKey:PREF_ALPHA])  gArrowAlpha = [d doubleForKey:PREF_ALPHA];
    if ([d objectForKey:PREF_THICK])  gArrowThick = [d doubleForKey:PREF_THICK];
    if ([d objectForKey:PREF_EVALCLR]) gArrowEvalColor = [d boolForKey:PREF_EVALCLR];
    if ([d objectForKey:PREF_QUALITY]) gTrackQuality = [d boolForKey:PREF_QUALITY];
    if ([d objectForKey:PREF_EVALLBL]) gShowEvalLabels = [d boolForKey:PREF_EVALLBL];
    if ([d objectForKey:PREF_DEPTH]) {
        gDepth = [d integerForKey:PREF_DEPTH];
        if (gDepth <= 20) gDepth = 1400 + (gDepth - 1) * 85;   // migrate old depth slider
    } else if ([d objectForKey:PREF_ELO]) {
        // legacy ELO slider -> nearest depth
        NSInteger e = [d integerForKey:PREF_ELO];
        NSInteger d = 4 + (e - 400) / 175;
        gDepth = MAX(1, MIN(20, d));
    }
    if (gDepth < 800) gDepth = 800; if (gDepth > 2600) gDepth = 2600;
    gUseMaia = YES;     // Maia 3 79M always
    if ([d objectForKey:PREF_EVALBAR]) gShowEvalBar = [d boolForKey:PREF_EVALBAR];
    if ([d objectForKey:PREF_KAUTO]) gKAuto = [d boolForKey:PREF_KAUTO];
    if ([d objectForKey:PREF_KBOOK]) gKBook = [d boolForKey:PREF_KBOOK];
    if ([d objectForKey:PREF_KREM]) gKAutoRematch = [d boolForKey:PREF_KREM];
    if ([d objectForKey:PREF_AUTOHIDE]) gAutoHide = [d boolForKey:PREF_AUTOHIDE];
    if ([d objectForKey:PREF_HIDEARROWS]) gHideArrows = [d boolForKey:PREF_HIDEARROWS];
    gArrowCount = 1;
}

static double evalToWinPct(double pawns, BOOL isMate, int mateIn) {
    if (isMate) return mateIn > 0 ? 100.0 : 0.0;
    double cp = pawns * 100.0;
    double w = 50.0 + 50.0 * (2.0 / (1.0 + exp(-0.00368208 * cp)) - 1.0);
    if (w < 0) w = 0; if (w > 100) w = 100;
    return w;
}

static void showQualityToast(NSString *text, UIColor *color);
static void styleFloatBtn(void);
static NSString *buildPGN(void);
static void kautoRematchKick(void);   // fwd: defined with the auto-play section
static double kautoFlagThresh(double peak);   // fwd: defined with the clock reader
static void fetchMove(NSString *fen);   // fwd: defined with the engine section
static void updateEvalBar(void);
static void removeEvalBar(void);

static NSString *formatEvalLabel(double evalUs, BOOL isMate, int mateIn) {
    if (isMate) return [NSString stringWithFormat:@"M%d", abs(mateIn)];
    if (gShowWinPct) return [NSString stringWithFormat:@"%.0f%%", evalToWinPct(evalUs, NO, 0)];
    return [NSString stringWithFormat:@"%+.1f", evalUs];
}

static NSString *qName(int i) {
    switch (i) {
        case Q_BRILLIANT: return @"Brilliant";  case Q_GREAT:   return @"Great";
        case Q_BOOK:      return @"Book";       case Q_FORCED:  return @"Forced";
        case Q_BEST:      return @"Best";       case Q_EXCELLENT: return @"Excellent";
        case Q_GOOD:      return @"Good";       case Q_INACC:   return @"Inaccuracy";
        case Q_MISS:      return @"Miss";       case Q_MISTAKE: return @"Mistake";
        default:          return @"Blunder";
    }
}
static NSString *qSymbol(int i) {
    switch (i) {
        case Q_BRILLIANT: return @"!!";  case Q_GREAT:   return @"!";
        case Q_BOOK:      return @"⟳";   case Q_FORCED:  return @"→";
        case Q_BEST:      return @"★";    case Q_EXCELLENT: return @"✓";
        case Q_GOOD:      return @"•";    case Q_INACC:   return @"?!";
        case Q_MISS:      return @"✗";    case Q_MISTAKE: return @"?";
        default:          return @"??";
    }
}
static UIColor *qColor(int i) {
    switch (i) {
        case Q_BRILLIANT: return [UIColor colorWithRed:0.0 green:0.78 blue:0.78 alpha:1];
        case Q_GREAT:     return [UIColor colorWithRed:0.30 green:0.55 blue:0.95 alpha:1];
        case Q_BOOK:      return [UIColor colorWithRed:0.60 green:0.48 blue:0.35 alpha:1];
        case Q_FORCED:    return [UIColor colorWithWhite:0.55 alpha:1];
        case Q_BEST:      return [UIColor systemGreenColor];
        case Q_EXCELLENT: return [UIColor colorWithRed:0.40 green:0.73 blue:0.42 alpha:1];
        case Q_GOOD:      return [UIColor systemTealColor];
        case Q_INACC:     return [UIColor systemYellowColor];
        case Q_MISS:      return [UIColor colorWithRed:0.95 green:0.45 blue:0.20 alpha:1];
        case Q_MISTAKE:   return [UIColor systemOrangeColor];
        default:          return [UIColor systemRedColor];
    }
}

static double moveAccuracy(double winBefore, double winAfter) {
    double wl = winBefore - winAfter; if (wl < 0) wl = 0;
    double a = 103.1668 * exp(-0.04354 * wl) - 3.1669;
    if (a < 0) a = 0; if (a > 100) a = 100;
    return a;
}

static int fenMaterial(NSString *fen, int color ) {
    NSString *place = [[fen componentsSeparatedByString:@" "] firstObject];
    int sum = 0;
    for (NSUInteger i = 0; i < place.length; i++) {
        unichar ch = [place characterAtIndex:i];
        BOOL isW = (ch >= 'A' && ch <= 'Z'), isB = (ch >= 'a' && ch <= 'z');
        if (!isW && !isB) continue;
        unichar u = isW ? ch : (unichar)(ch - 32);
        int v = (u=='P')?1 : (u=='N'||u=='B')?3 : (u=='R')?5 : (u=='Q')?9 : 0;
        if ((color == 0 && isW) || (color == 1 && isB)) sum += v;
    }
    return sum;
}

// Grade on win-% loss (chess.com-style) instead of raw centipawns — far more
// stable across shallow searches, so genuinely best moves stop showing as
// "Inaccuracy" from ±30cp eval noise.
static int classifyMove(double winLoss, BOOL playedBest, BOOL onlyGood, BOOL sacrificed,
                        BOOL playedBook, BOOL forcedOnly, double winBefore) {
    if (forcedOnly) return Q_FORCED;
    if (playedBook && winLoss <= 2.0) return Q_BOOK;
    if (playedBest && sacrificed) return Q_BRILLIANT;
    if (playedBest && onlyGood)   return Q_GREAT;
    if (winLoss <= 0.5)  return Q_BEST;
    if (winLoss <= 2.0)  return Q_EXCELLENT;
    if (winLoss <= 5.0)  return Q_GOOD;
    if (winLoss <= 10.0) return Q_INACC;
    if (winLoss > 10.0 && winBefore >= 85.0) return Q_MISS;   // threw away a won position
    if (winLoss <= 20.0) return Q_MISTAKE;
    return Q_BLUNDER;
}

// which game phase a position is in: opening (first 10 full moves), endgame
// (queens off the board), else middlegame — for the per-phase accuracy split
static int gamePhaseForFen(NSString *fen) {
    if (!fen.length) return PH_MIDDLEGAME;
    NSArray *parts = [fen componentsSeparatedByString:@" "];
    NSString *place = parts.firstObject ?: @"";
    int full = (parts.count > 5) ? [parts[5] intValue] : 0;
    if (full > 0 && full <= 10) return PH_OPENING;
    if ([place rangeOfString:@"Q"].location == NSNotFound &&
        [place rangeOfString:@"q"].location == NSNotFound) return PH_ENDGAME;
    return PH_MIDDLEGAME;
}

static void resetAccuracy(void) {
    gAccSum = 0; gAccCount = 0; gLastMoveQuality = nil;
    for (int i = 0; i < Q_COUNT; i++) gQ[i] = 0;
    for (int p = 0; p < PH_COUNT; p++) { gPhaseSum[p] = 0; gPhaseCnt[p] = 0; }
    gLastQualDone = nil;
    gQualBookMove = nil;
    gAnalyzeWaiting = nil;
}

static NSString *bookNextMove(NSString *fen);   // fwd (defined in the book section)
static NSString *inferPlayedMove(NSString *beforeFen, NSString *afterFen);   // fwd (board diff)
static BOOL beforeBookCheck(NSString *beforeFen, NSString *bookMove, NSString *played) {
    return (bookMove.length >= 4 && played.length >= 4 && [played isEqualToString:bookMove]);
}
// Records the position the user is about to move from (for grading).
static void noteUserEval(NSString *fen, double whiteEval, BOOL valid,
                         BOOL isMate, int mateIn,
                         double secondWhite, BOOL have2nd, int candCount) {
    // Remember the position the user is about to move from (for grading) and
    // whether it was still on the Catalan book ("Book" grade).
    gQualFen = [fen copy];
    gQualBookMove = (gMyColor >= 0) ? bookNextMove(fen) : nil;
}

static void analyzeUserMove(NSString *oppFen) {
    if (!gTrackQuality || !oppFen.length) return;
    if ([oppFen isEqualToString:gLastQualDone]) return;
    gLastQualDone = [oppFen copy];
    if (!gQualFen.length || [oppFen isEqualToString:gQualFen]) return;
    if (gMyColor < 0) return;

    // Defer the actual eval searches until the current game search finishes:
    // accuracy grading must never sit ahead of the move we are about to play.
    gAnalyzeWaiting = [oppFen copy];
}

// Runs after the game search completes. Grades the user's last move with TWO
// full-strength searches (position before the move at multipv 8, position
// after at multipv 1) — using the same engine/depth for both sides of the
// comparison, which is what makes the accuracy number trustworthy.
static void runDeferredAccuracy(void) {
    if (!gTrackQuality || !gAnalyzeWaiting.length || !gQualFen.length) return;
    NSString *afterFen = gAnalyzeWaiting;
    gAnalyzeWaiting = nil;
    NSString *beforeFen = [gQualFen copy];
    NSString *bookMove = gQualBookMove;      // book move at the before-position, or nil
    int userColor = gMyColor;

    NSInteger depth = 16;    // fixed analysis depth (accuracy tracking only)

    EngineGo([beforeFen UTF8String], (int)depth, 3500, 8,
             ^(const EngineLine *bl, int bc) {
        BOOL bStmWhite = ([beforeFen rangeOfString:@" w "].location != NSNotFound);
        BOOL bHave = bc > 0 && bl[0].hasScore;
        if (!bHave) return;                          // before-eval failed — skip
        BOOL bMate = bl[0].isMate;
        int bMateWhite = bStmWhite ? bl[0].score : -bl[0].score;
        double bestWhite = bMate ? 0 : (bl[0].score / 100.0) * (bStmWhite ? 1 : -1);
        double secondWhite = 0; BOOL have2nd = NO;
        if (bc >= 2 && bl[1].hasScore && !bl[1].isMate) {
            double cp = bl[1].score / 100.0;
            secondWhite = bStmWhite ? cp : -cp;
            have2nd = YES;
        }
        BOOL beforeMateUs = bMate && ((userColor == 1) ? (bMateWhite < 0) : (bMateWhite > 0));

        EngineGo([afterFen UTF8String], (int)depth, 3500, 1,
                 ^(const EngineLine *al, int ac) {
            BOOL aStmWhite = ([afterFen rangeOfString:@" w "].location != NSNotFound);
            BOOL aHave = ac > 0 && al[0].hasScore;
            if (!aHave) return;
            BOOL aMate = al[0].isMate;
            int aMateWhite = aStmWhite ? al[0].score : -al[0].score;
            double afterWhite = aMate ? 0 : (al[0].score / 100.0) * (aStmWhite ? 1 : -1);
            BOOL afterMateUs = aMate && ((userColor == 1) ? (aMateWhite < 0) : (aMateWhite > 0));

            dispatch_async(dispatch_get_main_queue(), ^{
                double beforeUs = (userColor == 1) ? -bestWhite : bestWhite;
                double afterUs  = (userColor == 1) ? -afterWhite : afterWhite;
                double secondUs = (userColor == 1) ? -secondWhite : secondWhite;

                // mate counts as 100% / 0% win chance for grading
                double winBefore = beforeMateUs ? 100.0 : (bMate ? 0.0 : evalToWinPct(beforeUs, NO, 0));
                double winAfter  = afterMateUs  ? 100.0 : (aMate ? 0.0 : evalToWinPct(afterUs,  NO, 0));
                double winLoss   = winBefore - winAfter;
                if (winLoss < 0) winLoss = 0;

                // what move did the user actually play? diff the two boards
                NSString *played = inferPlayedMove(beforeFen, afterFen);
                BOOL playedBook = beforeBookCheck(beforeFen, bookMove, played);

                BOOL playedBest = winLoss <= 0.5;
                BOOL onlyGood   = have2nd && !bMate && (beforeUs - secondUs) >= 1.5;

                int dBefore = fenMaterial(beforeFen, userColor) - fenMaterial(beforeFen, 1 - userColor);
                int dAfter  = fenMaterial(afterFen,  userColor) - fenMaterial(afterFen,  1 - userColor);
                BOOL sacrificed = (dAfter <= -2) && (dAfter < dBefore);

                // only legal move on the board = forced
                char legalBuf[256 * 6];
                BOOL forcedOnly = (StockfishLegalMoves([beforeFen UTF8String], legalBuf, 256) == 1);

                int cat = classifyMove(winLoss, playedBest, onlyGood, sacrificed,
                                       playedBook, forcedOnly, winBefore);
                gQ[cat]++;
                double acc = moveAccuracy(winBefore, winAfter);
                gAccSum += acc; gAccCount++;
                int ph = gamePhaseForFen(afterFen);
                gPhaseSum[ph] += acc; gPhaseCnt[ph]++;
                gLastMoveQuality = [NSString stringWithFormat:@"%@ (-%.1f%%)", qName(cat), winLoss];
                showQualityToast([NSString stringWithFormat:@"%@ %@", qSymbol(cat), qName(cat)], qColor(cat));
            });
        });
    });
}

static char gBoard[64];
static int  gSide;
static int  gCastle;
static int  gEp;
static int  gHalf;
static int  gFull;

static void parseFEN(NSString *fen) {
    memset(gBoard, ' ', 64);
    gSide = 0; gCastle = 0; gEp = -1; gHalf = 0; gFull = 1;
    gPrevBoardFEN = nil;
    if (!fen.length) fen = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
    NSArray *parts = [fen componentsSeparatedByString:@" "];
    NSString *placement = parts[0];
    int sq = 56;
    for (NSUInteger i = 0; i < placement.length; i++) {
        unichar c = [placement characterAtIndex:i];
        if (c == '/') { sq -= 16; }
        else if (c >= '1' && c <= '8') { sq += (c - '0'); }
        else { if (sq >= 0 && sq < 64) gBoard[sq] = (char)c; sq++; }
    }
    if (parts.count > 1) gSide = [[parts[1] lowercaseString] isEqualToString:@"b"] ? 1 : 0;
    if (parts.count > 2) {
        NSString *cas = parts[2];
        if ([cas containsString:@"K"]) gCastle |= 1;
        if ([cas containsString:@"Q"]) gCastle |= 2;
        if ([cas containsString:@"k"]) gCastle |= 4;
        if ([cas containsString:@"q"]) gCastle |= 8;
    }
    if (parts.count > 3 && ![parts[3] isEqualToString:@"-"]) {
        NSString *ep = parts[3];
        if (ep.length >= 2) {
            int file = [ep characterAtIndex:0] - 'a';
            int rank = [ep characterAtIndex:1] - '1';
            if (file >= 0 && file < 8 && rank >= 0 && rank < 8) gEp = rank * 8 + file;
        }
    }
    if (parts.count > 4) gHalf = [parts[4] intValue];
    if (parts.count > 5) gFull = [parts[5] intValue];
    // one-ply recapture bookkeeping: remember the position while the
    // OPPONENT is to move - diffing it against our turn isolates exactly
    // their last move (this is what makes instant recapture reliable)
    if (gMyColor >= 0 && (int)gSide != (int)gMyColor) {
        gPrevBoardFEN = [fen copy];
        gKPrevTurnFen = gPrevBoardFEN;
    }
}

static void applyMove(int from, int to, char promo) {
    if (from < 0 || from > 63 || to < 0 || to > 63) return;
    char piece = gBoard[from];
    char captured = gBoard[to];
    gBoard[from] = ' ';
    if ((piece == 'P' || piece == 'p') && to == gEp) {
        int capSq = (piece == 'P') ? to - 8 : to + 8;
        if (capSq >= 0 && capSq < 64) gBoard[capSq] = ' ';
    }
    if (piece == 'K' && from == 4) {
        if (to == 6) { gBoard[5] = gBoard[7]; gBoard[7] = ' '; }
        else if (to == 2) { gBoard[3] = gBoard[0]; gBoard[0] = ' '; }
    }
    if (piece == 'k' && from == 60) {
        if (to == 62) { gBoard[61] = gBoard[63]; gBoard[63] = ' '; }
        else if (to == 58) { gBoard[59] = gBoard[56]; gBoard[56] = ' '; }
    }
    if (promo) gBoard[to] = (gSide == 0) ? (char)toupper(promo) : (char)tolower(promo);
    else gBoard[to] = piece;
    gEp = -1;
    if (piece == 'P' && (to - from) == 16) gEp = from + 8;
    if (piece == 'p' && (from - to) == 16) gEp = from - 8;
    if (piece == 'K') gCastle &= ~3;
    if (piece == 'k') gCastle &= ~12;
    if (from == 0 || to == 0) gCastle &= ~2;
    if (from == 7 || to == 7) gCastle &= ~1;
    if (from == 56 || to == 56) gCastle &= ~8;
    if (from == 63 || to == 63) gCastle &= ~4;
    if (piece == 'P' || piece == 'p' || captured != ' ') gHalf = 0; else gHalf++;
    if (gSide == 1) gFull++;
    gSide = 1 - gSide;
}

static NSString *generateFEN(void) {
    NSMutableString *fen = [NSMutableString string];
    for (int rank = 7; rank >= 0; rank--) {
        int empty = 0;
        for (int file = 0; file < 8; file++) {
            char p = gBoard[rank * 8 + file];
            if (p == ' ') { empty++; }
            else {
                if (empty) { [fen appendFormat:@"%d", empty]; empty = 0; }
                [fen appendFormat:@"%c", p];
            }
        }
        if (empty) [fen appendFormat:@"%d", empty];
        if (rank > 0) [fen appendString:@"/"];
    }
    [fen appendFormat:@" %c ", gSide == 0 ? 'w' : 'b'];
    NSMutableString *cas = [NSMutableString string];
    if (gCastle & 1) [cas appendString:@"K"];
    if (gCastle & 2) [cas appendString:@"Q"];
    if (gCastle & 4) [cas appendString:@"k"];
    if (gCastle & 8) [cas appendString:@"q"];
    [fen appendString:cas.length ? cas : @"-"];
    if (gEp >= 0) [fen appendFormat:@" %c%c", 'a'+(gEp%8), '1'+(gEp/8)];
    else [fen appendString:@" -"];
    [fen appendFormat:@" %d %d", gHalf, gFull];
    return fen;
}

static NSString *TCN_TABLE = @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!?{~}(^)[_]@#$,./|-*+=";

static int tcnIndex(unichar c) {
    NSUInteger idx = [TCN_TABLE rangeOfString:[NSString stringWithCharacters:&c length:1]].location;
    return (idx == NSNotFound) ? -1 : (int)idx;
}

static NSString *decodeTCNToFEN(NSString *initialFEN, NSString *encoded) {
    parseFEN(initialFEN);
    gPgnStartFen = [initialFEN copy];
    if (!gUciSeq) gUciSeq = [NSMutableString string];
    [gUciSeq setString:@""];
    if (!encoded.length) return generateFEN();
    for (NSUInteger i = 0; i + 1 < encoded.length; i += 2) {
        int fromIdx = tcnIndex([encoded characterAtIndex:i]);
        int toIdx   = tcnIndex([encoded characterAtIndex:i + 1]);
        if (fromIdx < 0 || fromIdx > 63 || toIdx < 0) continue;
        int from = fromIdx, to;
        char promo = 0;
        if (toIdx <= 63) {
            to = toIdx;
        } else {
            int offset = toIdx - 64;
            int pieceIdx = offset / 3;
            int dir = offset % 3;
            static const char promoChars[] = "qnrb";
            if (pieceIdx < 4) promo = promoChars[pieceIdx];
            int fromFile = from % 8;
            int toFile = fromFile + dir - 1;
            to = (from >= 48) ? (56 + toFile) : (0 + toFile);
        }
        applyMove(from, to, promo);
        char u[6] = { (char)('a' + from % 8), (char)('1' + from / 8),
                      (char)('a' + to % 8),   (char)('1' + to / 8),
                      (char)(promo ? tolower((unsigned char)promo) : 0), 0 };
        [gUciSeq appendFormat:@"%s ", u];
    }
    return generateFEN();
}

static NSMutableArray<CALayer *> *gArrowLayers = nil;
static __weak UIView *gBoardView = nil;
static __weak UIView *gBotBoard  = nil;
static __weak UIView *gPuzzleBoard = nil;
static __weak UIView *gDrawBoard = nil;
static __weak UIView *gOnlineDrawBoard = nil;
static NSDate *gBotSeen    = nil;
static NSDate *gOnlineSeen = nil;
static NSArray *gCurrentArrows = nil;
static BOOL    gArrowFlipped = NO;

static CGPoint squareToPoint(int sq, CGRect bounds, BOOL flipped) {
    int file = sq % 8;
    int rank = sq / 8;
    CGFloat sqW = bounds.size.width / 8.0;
    CGFloat sqH = bounds.size.height / 8.0;
    CGFloat x, y;
    if (flipped) {
        x = (7 - file) * sqW + sqW / 2.0;
        y = rank * sqH + sqH / 2.0;
    } else {
        x = file * sqW + sqW / 2.0;
        y = (7 - rank) * sqH + sqH / 2.0;
    }
    return CGPointMake(x, y);
}

static BOOL parseMoveUCI(NSString *move, int *fromSq, int *toSq) {
    if (move.length < 4) return NO;
    int ff = [move characterAtIndex:0] - 'a';
    int fr = [move characterAtIndex:1] - '1';
    int tf = [move characterAtIndex:2] - 'a';
    int tr = [move characterAtIndex:3] - '1';
    if (ff < 0 || ff > 7 || fr < 0 || fr > 7 || tf < 0 || tf > 7 || tr < 0 || tr > 7) return NO;
    *fromSq = fr * 8 + ff;
    *toSq   = tr * 8 + tf;
    return YES;
}

static UIBezierPath *arrowPath(CGPoint from, CGPoint to, CGFloat headLen, CGFloat headW, CGFloat shaftW) {
    CGFloat dx = to.x - from.x, dy = to.y - from.y;
    CGFloat len = sqrtf(dx * dx + dy * dy);
    if (len < 1) return nil;

    CGFloat ux = dx / len, uy = dy / len;
    CGFloat px = -uy,      py = ux;

    CGPoint shaftL1 = { from.x + px * shaftW / 2, from.y + py * shaftW / 2 };
    CGPoint shaftR1 = { from.x - px * shaftW / 2, from.y - py * shaftW / 2 };
    CGPoint neckL   = { to.x - ux * headLen + px * shaftW / 2, to.y - uy * headLen + py * shaftW / 2 };
    CGPoint neckR   = { to.x - ux * headLen - px * shaftW / 2, to.y - uy * headLen - py * shaftW / 2 };
    CGPoint wingL   = { to.x - ux * headLen + px * headW / 2,  to.y - uy * headLen + py * headW / 2 };
    CGPoint wingR   = { to.x - ux * headLen - px * headW / 2,  to.y - uy * headLen - py * headW / 2 };

    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:shaftL1];
    [path addLineToPoint:neckL];
    [path addLineToPoint:wingL];
    [path addLineToPoint:to];
    [path addLineToPoint:wingR];
    [path addLineToPoint:neckR];
    [path addLineToPoint:shaftR1];
    [path closePath];
    return path;
}

static void clearArrow(void) {
    if (gArrowLayers) {
        for (CALayer *l in gArrowLayers) [l removeFromSuperlayer];
        [gArrowLayers removeAllObjects];
    }
    gCurrentArrows = nil;
}

static CAShapeLayer *buildArrowLayer(NSString *moveUCI, CGRect bounds, BOOL flipped,
                                     double evalForUs, int rank) {
    int fromSq = 0, toSq = 0;
    if (!parseMoveUCI(moveUCI, &fromSq, &toSq)) return nil;
    if (bounds.size.width < 8) return nil;

    CGFloat sqSize = bounds.size.width / 8.0;
    CGPoint fromPt = squareToPoint(fromSq, bounds, flipped);
    CGPoint toPt   = squareToPoint(toSq,   bounds, flipped);

    CGFloat t = gArrowThick;
    UIBezierPath *path = arrowPath(fromPt, toPt, sqSize * 0.45, sqSize * 0.65 * t, sqSize * 0.25 * t);
    if (!path) return nil;

    CGFloat a = gArrowAlpha;
    UIColor *fillColor, *strokeColor;
    if (rank > 0) {

        CGFloat sa = a * 0.55;
        fillColor   = [UIColor colorWithRed:0.55 green:0.55 blue:0.6 alpha:sa];
        strokeColor = [UIColor colorWithRed:0.35 green:0.35 blue:0.4 alpha:MIN(1.0, sa + 0.2)];
    } else if (!gArrowEvalColor) {
        fillColor   = [UIColor colorWithRed:0.2 green:0.8 blue:0.2 alpha:a];
        strokeColor = [UIColor colorWithRed:0.1 green:0.5 blue:0.1 alpha:MIN(1.0, a + 0.2)];
    } else if (evalForUs > 1.0) {
        fillColor   = [UIColor colorWithRed:0.2 green:0.8 blue:0.2 alpha:a];
        strokeColor = [UIColor colorWithRed:0.1 green:0.5 blue:0.1 alpha:MIN(1.0, a + 0.2)];
    } else if (evalForUs < -1.0) {
        fillColor   = [UIColor colorWithRed:0.9 green:0.2 blue:0.2 alpha:a];
        strokeColor = [UIColor colorWithRed:0.6 green:0.1 blue:0.1 alpha:MIN(1.0, a + 0.2)];
    } else {
        fillColor   = [UIColor colorWithRed:0.95 green:0.75 blue:0.1 alpha:a];
        strokeColor = [UIColor colorWithRed:0.7  green:0.55 blue:0.0 alpha:MIN(1.0, a + 0.2)];
    }

    CAShapeLayer *layer = [CAShapeLayer layer];
    layer.path = path.CGPath;
    layer.fillColor = fillColor.CGColor;
    layer.strokeColor = strokeColor.CGColor;
    layer.lineWidth = 1.5;
    layer.zPosition = 9999 - rank;
    return layer;
}

static void drawArrowsCore(UIView *board, BOOL flipped) {
    if (!board || !board.window || !gCurrentArrows.count) return;
    CGRect bounds = board.bounds;
    CGFloat sqSize = bounds.size.width / 8.0;
    if (!gArrowLayers) gArrowLayers = [NSMutableArray array];
    for (CALayer *l in gArrowLayers) [l removeFromSuperlayer];
    [gArrowLayers removeAllObjects];

    for (NSDictionary *a in gCurrentArrows) {
        CAShapeLayer *layer = buildArrowLayer(a[@"move"], bounds, flipped,
                                              [a[@"eval"] doubleValue], [a[@"rank"] intValue]);
        if (layer) { [board.layer addSublayer:layer]; [gArrowLayers addObject:layer]; }

        NSString *label = a[@"label"];
        int fromSq = 0, toSq = 0;
        if (gShowEvalLabels && label.length && parseMoveUCI(a[@"move"], &fromSq, &toSq)) {
            CGPoint toPt = squareToPoint(toSq, bounds, flipped);
            CATextLayer *tl = [CATextLayer layer];
            tl.string = label;
            tl.fontSize = MAX(8.0, sqSize * 0.30);
            tl.alignmentMode = kCAAlignmentCenter;
            tl.foregroundColor = [UIColor whiteColor].CGColor;
            tl.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.6].CGColor;
            tl.cornerRadius = 3; tl.masksToBounds = YES;
            tl.contentsScale = [UIScreen mainScreen].scale;
            CGFloat lw = sqSize * 0.7, lh = sqSize * 0.36;
            tl.frame = CGRectMake(toPt.x - lw / 2, toPt.y - lh / 2, lw, lh);
            tl.zPosition = 10001;
            [board.layer addSublayer:tl]; [gArrowLayers addObject:tl];
        }
    }
}

static void reassertArrow(UIView *board);
static BOOL isBoardOnScreen(UIView *v);

static void drawArrowsOnBoard(NSArray *arrows, UIView *board, BOOL flipped) {
    dispatch_async(dispatch_get_main_queue(), ^{
        clearArrow();
        if (gHideArrows) { gCurrentArrows = nil; return; }   // user/auto-hide active
        gCurrentArrows = [arrows copy];
        gArrowFlipped = flipped;
        drawArrowsCore(board, flipped);
        if (gArrowLayers.count)
            dbg([NSString stringWithFormat:@"arrows: %lu", (unsigned long)gArrowLayers.count]);

        for (double delay = 0.4; delay <= 2.0; delay += 0.5) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ reassertArrow(board); });
        }
        // Auto-Hide: fade arrows + eval after a natural human glance time
        if (gAutoHide) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (gAutoHide) {
                    gHideArrows = YES;
                    clearArrow();
                    removeEvalBar();
                    dbg(@"auto-hide: arrows+eval cleared");
                }
            });
        }
    });
}

static void reassertArrow(UIView *board) {
    if (!gCurrentArrows.count || !board || !board.window) return;
    CALayer *first = gArrowLayers.firstObject;
    if (first && first.superlayer == board.layer) return;
    drawArrowsCore(board, gArrowFlipped);
}

static void showSettingsMenu(void);

@interface CHAssistBtnHandler : NSObject
+ (void)floatBtnTapped;
+ (void)handlePan:(UIPanGestureRecognizer *)pan;
+ (void)handleLongPress:(UILongPressGestureRecognizer *)lp;
@end

@implementation CHAssistBtnHandler
+ (void)floatBtnTapped {
    if (gSkipNextTap) { gSkipNextTap = NO; return; }
    showSettingsMenu();
}
+ (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *btn = pan.view;
    UIView *container = btn.superview;
    CGPoint translation = [pan translationInView:container];
    btn.center = CGPointMake(btn.center.x + translation.x, btn.center.y + translation.y);
    [pan setTranslation:CGPointZero inView:container];
}
+ (void)handleLongPress:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    gSkipNextTap = YES;
    gEnabled = !gEnabled;
    savePrefs();
    if (!gEnabled) clearArrow();
    styleFloatBtn();
    dbg([NSString stringWithFormat:@"quick toggle: %@", gEnabled ? @"ON" : @"OFF"]);
    showQualityToast(gEnabled ? @"Assistant On" : @"Assistant Paused",
                     gEnabled ? CH_ACCENT : [UIColor colorWithRed:0.80 green:0.26 blue:0.26 alpha:1.0]);
}
@end

static UIWindow *gBtnWin = nil;
static UIButton *gFloatBtn = nil;

static void styleFloatBtn(void) {
    if (!gFloatBtn) return;
    gFloatBtn.layer.borderColor = gEnabled
        ? [CH_ACCENT colorWithAlphaComponent:0.65].CGColor
        : [UIColor colorWithRed:0.85 green:0.28 blue:0.30 alpha:0.85].CGColor;
    gFloatBtn.backgroundColor = gEnabled
        ? CH_BG
        : [UIColor colorWithRed:0.14 green:0.08 blue:0.09 alpha:0.96];
}

static void setupFloatingButton(void) {
    if (gBtnWin) return;

    UIWindowScene *activeScene = nil;
    if (@available(iOS 13, *)) {
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (sc.activationState == UISceneActivationStateForegroundActive &&
                [sc isKindOfClass:[UIWindowScene class]]) {
                activeScene = (UIWindowScene *)sc;
                break;
            }
        }
    }

    if (@available(iOS 13, *)) {
        if (activeScene) gBtnWin = [[UIWindow alloc] initWithWindowScene:activeScene];
    }
    if (!gBtnWin) gBtnWin = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];

    gBtnWin.windowLevel = UIWindowLevelAlert + 2;
    gBtnWin.backgroundColor = [UIColor clearColor];
    gBtnWin.userInteractionEnabled = YES;
    gBtnWin.rootViewController = [[UIViewController alloc] init];
    gBtnWin.rootViewController.view.backgroundColor = [UIColor clearColor];

    gBtnWin.rootViewController.view.userInteractionEnabled = YES;

    CGFloat btnSize = 44;
    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;
    CGFloat x = screenW - btnSize - 10;
    CGFloat y = screenH * 0.45;

    gFloatBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    gFloatBtn.frame = CGRectMake(x, y, btnSize, btnSize);
    gFloatBtn.layer.cornerRadius = 16;
    gFloatBtn.layer.borderWidth = 1.0;
    gFloatBtn.layer.shadowColor = CH_ACCENT.CGColor;
    gFloatBtn.layer.shadowOpacity = 0.45;
    gFloatBtn.layer.shadowRadius = 8;
    gFloatBtn.layer.shadowOffset = CGSizeMake(0, 3);
    styleFloatBtn();
    [gFloatBtn setTitle:@"♟" forState:UIControlStateNormal];
    gFloatBtn.titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightMedium];
    [gFloatBtn addTarget:[CHAssistBtnHandler class] action:@selector(floatBtnTapped) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:[CHAssistBtnHandler class] action:@selector(handlePan:)];
    [gFloatBtn addGestureRecognizer:pan];

    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
        initWithTarget:[CHAssistBtnHandler class] action:@selector(handleLongPress:)];
    lp.minimumPressDuration = 0.45;
    [gFloatBtn addGestureRecognizer:lp];

    [gBtnWin.rootViewController.view addSubview:gFloatBtn];
    gBtnWin.hidden = NO;
    [gBtnWin makeKeyAndVisible];
    dbg(@"GUI: floating button created");

    [[UIApplication sharedApplication].delegate.window makeKeyWindow];
}

%hook UIWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self == gBtnWin) {

        CGPoint btnPoint = [gFloatBtn convertPoint:point fromView:self.rootViewController.view];
        if ([gFloatBtn pointInside:btnPoint withEvent:event]) {
            return gFloatBtn;
        }
        return nil;
    }
    return %orig;
}
%end

static UIWindow *gMenuWin = nil;

static UIWindow *menuWin(void) {
    if (gMenuWin) return gMenuWin;
    if (@available(iOS 13, *)) {
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (sc.activationState == UISceneActivationStateForegroundActive &&
                [sc isKindOfClass:[UIWindowScene class]]) {
                gMenuWin = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)sc];
                break;
            }
        }
    }
    if (!gMenuWin) gMenuWin = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    gMenuWin.windowLevel = UIWindowLevelAlert + 3;
    gMenuWin.rootViewController = [[UIViewController alloc] init];
    gMenuWin.backgroundColor = [UIColor clearColor];
    gMenuWin.hidden = YES;
    return gMenuWin;
}

static void hideMenu(void) {
    gMenuWin.hidden = YES;
    [[UIApplication sharedApplication].delegate.window makeKeyWindow];
}

static void showAC(UIAlertController *ac) {
    UIWindow *w = menuWin();
    w.hidden = NO;
    [w makeKeyAndVisible];
    UIViewController *r = w.rootViewController;
    if (r.presentedViewController)
        [r dismissViewControllerAnimated:NO completion:^{ [r presentViewController:ac animated:YES completion:nil]; }];
    else [r presentViewController:ac animated:YES completion:nil];
}

static UIView *findBoardArea(UIView *view, int depth);

static void showDebugLog(void) {
    NSString *logStr = gLog.count ? [gLog componentsJoinedByString:@"\n"] : @"No entries.";
    UIAlertController *ac = [UIAlertController
        alertControllerWithTitle:@"Debug Log"
        message:logStr
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"📋 Copy Logs" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *_) {
            [UIPasteboard generalPasteboard].string = logStr;
            hideMenu();
        }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Clear" style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *_) { [gLog removeAllObjects]; hideMenu(); }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *_) { hideMenu(); }]];
    showAC(ac);
}

static void showCredits(void) {
    UIAlertController *ac = [UIAlertController
        alertControllerWithTitle:@"Zephyr"
        message:@"Made by @epicccccc\n\nYouTube: @epicccccc\nDiscord: itzzace.\n\nSF18 + Auto Play by Yousseif\nGitHub: usif-x"
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *_) { hideMenu(); }]];
    showAC(ac);
}

#if 0
static void reopenSettings(void) {
    hideMenu();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ showSettingsMenu(); });
}
#endif

static void redrawArrows(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *b = gDrawBoard ?: gBoardView;
        if (b && b.window && gCurrentArrows.count) drawArrowsCore(b, gArrowFlipped);
    });
}

#if 0
static void showEloMenu(void) {
    UIAlertController *ac = [UIAlertController
        alertControllerWithTitle:@"Set ELO"
        message:@"Higher = stronger but riskier. ⚠️ = above ~1500 (ban risk)."
        preferredStyle:UIAlertControllerStyleActionSheet];

    NSArray *levels = @[@400, @600, @800, @1000, @1200, @1400, @1600, @1800,
                        @2000, @2200, @2400, @2800, @3200, @3500];
    NSArray *names  = @[@"400 Novice", @"600 Beginner", @"800 Casual", @"1000 Improving",
                        @"1200 Intermediate", @"1400 Club", @"1600 Strong Club", @"1800 Expert",
                        @"2000 Candidate Master", @"2200 Master", @"2400 IM/GM",
                        @"2800 Super-GM", @"3200 Engine", @"3500 Max"];
    for (NSUInteger i = 0; i < levels.count; i++) {
        NSInteger lvl = [levels[i] integerValue];
        [ac addAction:[UIAlertAction
            actionWithTitle:[NSString stringWithFormat:@"%@%@%@", names[i],
                             lvl > 1500 ? @" ⚠️" : @"", lvl == gElo ? @" ✓" : @""]
            style:UIAlertActionStyleDefault
            handler:^(UIAlertAction *_) {
                gElo = lvl;
                savePrefs();
                dbg([NSString stringWithFormat:@"ELO set to %ld", (long)lvl]);
                if (lvl > 1500) {
                    UIAlertController *w = [UIAlertController
                        alertControllerWithTitle:@"⚠️ Ban Risk"
                        message:@"Playing above ~1500 strength is much easier for Chess.com's "
                                 "fair-play system to detect and greatly increases your risk of "
                                 "an account ban. Lower ELO is safer."
                        preferredStyle:UIAlertControllerStyleAlert];
                    [w addAction:[UIAlertAction actionWithTitle:@"I understand"
                        style:UIAlertActionStyleDestructive
                        handler:^(UIAlertAction *_2) { hideMenu(); }]];
                    showAC(w);
                } else {
                    hideMenu();
                }
            }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *_) { hideMenu(); }]];

    UIPopoverPresentationController *pop = ac.popoverPresentationController;
    if (pop) {
        UIView *v = menuWin().rootViewController.view;
        pop.sourceView = v;
        pop.sourceRect = CGRectMake(CGRectGetMidX(v.bounds), CGRectGetMidY(v.bounds), 0, 0);
        pop.permittedArrowDirections = 0;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ showAC(ac); });
}

static void showArrowStyleMenu(void) {
    NSString *opacityTxt = [NSString stringWithFormat:@"Opacity: %.0f%%", gArrowAlpha * 100];
    NSString *thickTxt   = gArrowThick < 0.85 ? @"Thickness: Thin" :
                           (gArrowThick > 1.2 ? @"Thickness: Thick" : @"Thickness: Normal");
    UIAlertController *ac = [UIAlertController
        alertControllerWithTitle:@"Arrow Style" message:nil
        preferredStyle:UIAlertControllerStyleActionSheet];

    [ac addAction:[UIAlertAction
        actionWithTitle:[NSString stringWithFormat:@"Color: %@", gArrowEvalColor ? @"By Eval" : @"Green"]
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
            gArrowEvalColor = !gArrowEvalColor; savePrefs(); redrawArrows();
            hideMenu(); dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3*NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ showArrowStyleMenu(); });
        }]];
    [ac addAction:[UIAlertAction actionWithTitle:opacityTxt
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
            CGFloat steps[] = {0.4, 0.55, 0.7, 0.85, 1.0};
            int idx = 0; for (int i = 0; i < 5; i++) if (gArrowAlpha >= steps[i] - 0.01) idx = i;
            gArrowAlpha = steps[(idx + 1) % 5]; savePrefs(); redrawArrows();
            hideMenu(); dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3*NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ showArrowStyleMenu(); });
        }]];
    [ac addAction:[UIAlertAction actionWithTitle:thickTxt
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
            gArrowThick = gArrowThick < 0.85 ? 1.0 : (gArrowThick > 1.2 ? 0.7 : 1.4);
            savePrefs(); redrawArrows();
            hideMenu(); dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3*NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ showArrowStyleMenu(); });
        }]];
    [ac addAction:[UIAlertAction
        actionWithTitle:[NSString stringWithFormat:@"Eval Labels: %@", gShowEvalLabels ? @"On" : @"Off"]
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
            gShowEvalLabels = !gShowEvalLabels; savePrefs(); redrawArrows();
            hideMenu(); dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3*NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ showArrowStyleMenu(); });
        }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"‹ Back" style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *_) { reopenSettings(); }]];

    UIPopoverPresentationController *pop = ac.popoverPresentationController;
    if (pop) {
        UIView *v = menuWin().rootViewController.view;
        pop.sourceView = v;
        pop.sourceRect = CGRectMake(CGRectGetMidX(v.bounds), CGRectGetMidY(v.bounds), 0, 0);
        pop.permittedArrowDirections = 0;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ showAC(ac); });
}

static void showSettingsMenu(void) {
    NSString *accLine = @"";
    if (gTrackQuality && gAccCount > 0) {
        accLine = [NSString stringWithFormat:@"\nAccuracy: %.0f%% (%d moves)\n✓%d  ?!%d  ?%d  ??%d%@",
                   gAccSum / gAccCount, gAccCount, gQGood, gQInacc, gQMist, gQBlund,
                   gLastMoveQuality.length ? [@"\nLast: " stringByAppendingString:gLastMoveQuality] : @""];
    }
    UIAlertController *ac = [UIAlertController
        alertControllerWithTitle:@"Zephyr"
        message:[NSString stringWithFormat:@"ELO: %ld | %@ | Depth: %ld\nPlaying: %@%@\n\nby @epicccccc",
                 (long)gElo, gEnabled ? @"ON" : @"OFF", (long)eloToDepth(gElo),
                 gMyColor == 0 ? @"White" : (gMyColor == 1 ? @"Black" : @"Unknown"), accLine]
        preferredStyle:UIAlertControllerStyleActionSheet];

    [ac addAction:[UIAlertAction
        actionWithTitle:[NSString stringWithFormat:@"🎚 Set ELO (%ld)%@", (long)gElo,
                         gElo > 1500 ? @" ⚠️" : @""]
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *_) {
            hideMenu();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ showEloMenu(); });
        }]];

    [ac addAction:[UIAlertAction
        actionWithTitle:[NSString stringWithFormat:@"📊 Eval: %@", gShowWinPct ? @"Win %" : @"Centipawn"]
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *_) {
            gShowWinPct = !gShowWinPct; savePrefs();
            dbg([NSString stringWithFormat:@"Eval display: %@", gShowWinPct ? @"win%" : @"cp"]);
            reopenSettings();
        }]];

    [ac addAction:[UIAlertAction actionWithTitle:@"🎨 Arrow Style"
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *_) {
            hideMenu();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ showArrowStyleMenu(); });
        }]];

    [ac addAction:[UIAlertAction
        actionWithTitle:[NSString stringWithFormat:@"🎯 Move Analysis: %@", gTrackQuality ? @"On" : @"Off"]
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *_) {
            gTrackQuality = !gTrackQuality; savePrefs();
            if (!gTrackQuality) resetAccuracy();
            dbg([NSString stringWithFormat:@"Move analysis: %@", gTrackQuality ? @"on" : @"off"]);
            reopenSettings();
        }]];

    [ac addAction:[UIAlertAction
        actionWithTitle:gEnabled ? @"⏸ Disable" : @"▶ Enable"
        style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *_) {
            gEnabled = !gEnabled;
            savePrefs();
            if (!gEnabled) clearArrow();
            dbg([NSString stringWithFormat:@"Toggled: %@", gEnabled ? @"ON" : @"OFF"]);
            hideMenu();
        }]];

    [ac addAction:[UIAlertAction actionWithTitle:@"📋 Debug Log"
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *_) {
            hideMenu();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ showDebugLog(); });
        }]];

    [ac addAction:[UIAlertAction actionWithTitle:@"Credits"
        style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *_) {
            hideMenu();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ showCredits(); });
        }]];

    [ac addAction:[UIAlertAction actionWithTitle:@"Close"
        style:UIAlertActionStyleCancel
        handler:^(UIAlertAction *_) { hideMenu(); }]];

    UIPopoverPresentationController *pop = ac.popoverPresentationController;
    if (pop) {
        UIView *v = menuWin().rootViewController.view;
        pop.sourceView = v;
        pop.sourceRect = CGRectMake(CGRectGetMidX(v.bounds), CGRectGetMidY(v.bounds), 0, 0);
        pop.permittedArrowDirections = 0;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ showAC(ac); });
}
#endif

@interface CHPad : UILabel @end
@implementation CHPad
- (void)drawTextInRect:(CGRect)r {
    [super drawTextInRect:UIEdgeInsetsInsetRect(r, UIEdgeInsetsMake(3, 9, 3, 9))];
}
- (CGSize)intrinsicContentSize {
    CGSize s = [super intrinsicContentSize];
    return CGSizeMake(s.width + 18, s.height + 6);
}
@end

static NSString *ecoName(void) {
    if (!gUciSeq || !gUciSeq.length) return nil;
    static NSDictionary<NSString *, NSString *> *sTable = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sTable = @{
            @"e2e4 e7e5":                                   @"Open Game",
            @"e2e4 e7e5 g1f3 b8c6 f1b5":                    @"Ruy Lopez",
            @"e2e4 e7e5 g1f3 b8c6 f1b5 a7a6":               @"Ruy Lopez, Closed",
            @"e2e4 e7e5 g1f3 b8c6 f1b5 g8f6":               @"Ruy Lopez, Berlin",
            @"e2e4 e7e5 g1f3 b8c6 f1c4":                    @"Italian Game",
            @"e2e4 e7e5 g1f3 b8c6 d2d4":                    @"Scotch Game",
            @"e2e4 e7e5 g1f3 g8f6":                         @"Petrov Defense",
            @"e2e4 e7e5 g1f3 f8c5":                         @"Giuoco Piano",
            @"e2e4 e7e5 b1c3":                              @"Vienna Game",
            @"e2e4 e7e5 f2f4":                              @"King's Gambit",
            @"e2e4 c7c5":                                   @"Sicilian Defense",
            @"e2e4 c7c5 c2c3":                              @"Sicilian, Alapin",
            @"e2e4 c7c5 b1c3":                              @"Sicilian, Closed",
            @"e2e4 c7c5 g2g3":                              @"Sicilian, Fianchetto",
            @"e2e4 c7c5 g1f3 b8c6":                         @"Sicilian, Old",
            @"e2e4 c7c5 g1f3 d7d6":                         @"Sicilian, Open",
            @"e2e4 c7c5 g1f3 e7e6":                         @"Sicilian, French",
            @"e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 g1d4 g8f6 b1c3 a7a6": @"Sicilian, Najdorf",
            @"e2e4 e7e6":                                   @"French Defense",
            @"e2e4 c7c6":                                   @"Caro-Kann Defense",
            @"e2e4 d7d6":                                   @"Pirc Defense",
            @"e2e4 d7d5":                                   @"Scandinavian Defense",
            @"e2e4 g8f6":                                   @"Alekhine Defense",
            @"d2d4 d7d5":                                   @"Closed Game",
            @"d2d4 d7d5 c2c4":                              @"Queen's Gambit",
            @"d2d4 d7d5 c2c4 e7e6":                         @"Queen's Gambit Declined",
            @"d2d4 d7d5 c2c4 c7c6":                         @"Slav Defense",
            @"d2d4 d7d5 c2c4 d5c4":                         @"Queen's Gambit Accepted",
            @"d2d4 g8f6":                                   @"Indian Defense",
            @"d2d4 g8f6 c2c4 e7e6":                         @"Indian, Queen's",
            @"d2d4 g8f6 c2c4 g7g6":                         @"King's Indian / Grünfeld",
            @"d2d4 g8f6 g1f3 g7g6":                         @"King's Indian Attack",
            @"d2d4 f7f5":                                   @"Dutch Defense",
            @"c2c4":                                        @"English Opening",
            @"c2c4 e7e5":                                   @"English, Reversed Sicilian",
            @"c2c4 g8f6":                                   @"English, Anglo-Indian",
            @"g1f3 d7d5 c2c4":                              @"Réti Opening",
            @"f2f4":                                        @"Bird's Opening",
        };
    });
    NSString *seq = [gUciSeq stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    __block NSString *best = nil;
    __block NSUInteger bestLen = 0;
    [sTable enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
        if ([seq hasPrefix:k] && k.length > bestLen) { best = v; bestLen = k.length; }
    }];
    return best;
}

static NSString *engineName(void) {
    return @"Maia 3 79M · human";
}

@interface CHSettingsPanel : UIView {
    UIView      *_card;
    UIStackView *_stack;
    UIScrollView *_scroll;
    UILabel     *_eloValue;
    UILabel     *_eloTier;
    UILabel     *_opValue;
}
@end

@implementation CHSettingsPanel

+ (void)show {
    UIWindow *w = menuWin();
    w.hidden = NO; [w makeKeyAndVisible];
    UIView *root = w.rootViewController.view;
    for (UIView *v in [root.subviews copy])
        if ([v isKindOfClass:[CHSettingsPanel class]]) [v removeFromSuperview];
    CHSettingsPanel *p = [[CHSettingsPanel alloc] initWithFrame:root.bounds];
    p.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [root addSubview:p];
    [p build];
    [p animateIn];
}

- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        self.backgroundColor = [UIColor clearColor];
        UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(bgTap:)];
        t.cancelsTouchesInView = NO;
        [self addGestureRecognizer:t];
    }
    return self;
}

- (void)bgTap:(UITapGestureRecognizer *)g {
    CGPoint p = [g locationInView:self];
    if (_card && CGRectContainsPoint(_card.frame, p)) return;
    [self animateOut];
}

- (UILabel *)lbl:(NSString *)t size:(CGFloat)s weight:(UIFontWeight)w color:(UIColor *)c {
    UILabel *l = [[UILabel alloc] init];
    l.text = t; l.textColor = c; l.font = [UIFont systemFontOfSize:s weight:w];
    l.numberOfLines = 1;
    NSLayoutConstraint *h = [l.heightAnchor constraintGreaterThanOrEqualToConstant:ceil(s * 1.35)];
    h.priority = 999; h.active = YES;
    return l;
}

- (UIView *)sep {
    UIView *s = [[UIView alloc] init];
    s.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    [s.heightAnchor constraintEqualToConstant:1].active = YES;
    return s;
}

- (UIView *)sliderRow:(UISlider *)s {
    s.translatesAutoresizingMaskIntoConstraints = NO;
    NSLayoutConstraint *h = [s.heightAnchor constraintEqualToConstant:32];
    h.priority = 999; h.active = YES;
    UIView *box = [[UIView alloc] init];
    [box addSubview:s];
    [NSLayoutConstraint activateConstraints:@[
        [s.topAnchor constraintEqualToAnchor:box.topAnchor constant:2],
        [s.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-2],
        [s.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
        [s.trailingAnchor constraintEqualToAnchor:box.trailingAnchor]]];
    return box;
}

- (UILabel *)sectionLabel:(NSString *)t {
    UILabel *l = [[UILabel alloc] init];
    l.text = t.uppercaseString;
    l.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    l.textColor = CH_ACCENT;
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:l.text attributes:@{
        NSFontAttributeName: l.font,
        NSForegroundColorAttributeName: l.textColor,
        NSKernAttributeName: @1.2
    }];
    l.attributedText = attr;
    NSLayoutConstraint *h = [l.heightAnchor constraintGreaterThanOrEqualToConstant:16];
    h.priority = 999; h.active = YES;
    return l;
}

- (UIView *)group:(UIView *)inner {
    UIView *box = [[UIView alloc] init];
    box.backgroundColor = CH_TILE;
    box.layer.cornerRadius = 16;
    box.layer.borderWidth = 1;
    box.layer.borderColor = CH_TILE_BORDER.CGColor;
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor constraintEqualToAnchor:box.topAnchor constant:12],
        [inner.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-12],
        [inner.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
        [inner.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14]]];
    return box;
}

- (UIView *)rowTitle:(NSString *)t control:(UIView *)ctrl {
    UILabel *l = [self lbl:t size:15 weight:UIFontWeightMedium color:UIColor.whiteColor];
    NSMutableArray *arr = [NSMutableArray array];
    if (ctrl) {
        ctrl.translatesAutoresizingMaskIntoConstraints = NO;
        [arr addObject:l];
        [arr addObject:ctrl];
    } else {
        [arr addObject:l];
    }
    UIStackView *h = [[UIStackView alloc] initWithArrangedSubviews:arr];
    h.axis = UILayoutConstraintAxisHorizontal; h.alignment = UIStackViewAlignmentCenter;
    h.distribution = UIStackViewDistributionFill;
    [l setContentHuggingPriority:250 forAxis:UILayoutConstraintAxisHorizontal];
    if (ctrl) {
        [ctrl setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        [ctrl setContentCompressionResistancePriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        if ([ctrl isKindOfClass:[UISlider class]]) [ctrl.widthAnchor constraintEqualToConstant:150].active = YES;
    }
    return h;
}

- (void)styleSeg:(UISegmentedControl *)s {
    if (@available(iOS 13, *)) {
        s.selectedSegmentTintColor = CH_ACCENT;
        s.backgroundColor = [UIColor colorWithWhite:1 alpha:0.1];
        [s setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.whiteColor} forState:UIControlStateNormal];
        [s setTitleTextAttributes:@{NSForegroundColorAttributeName:UIColor.whiteColor} forState:UIControlStateSelected];
    }
    [s setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
}

- (UISwitch *)switchOn:(BOOL)on sel:(SEL)sel {
    UISwitch *sw = [[UISwitch alloc] init];
    sw.on = on; sw.onTintColor = CH_ACCENT;
    [sw addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    return sw;
}

- (CHPad *)chip:(NSString *)t color:(UIColor *)col {
    CHPad *p = [[CHPad alloc] init];
    p.text = t; p.font = [UIFont boldSystemFontOfSize:13];
    p.textColor = UIColor.whiteColor; p.textAlignment = NSTextAlignmentCenter;
    p.backgroundColor = [col colorWithAlphaComponent:0.9];
    p.layer.cornerRadius = 8; p.clipsToBounds = YES;
    return p;
}

- (UIButton *)bigBtn:(NSString *)t color:(UIColor *)col sel:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    b.backgroundColor = col; b.layer.cornerRadius = 14;
    [b.heightAnchor constraintEqualToConstant:50].active = YES;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIButton *)smallBtn:(NSString *)t sel:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    b.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
    b.backgroundColor = CH_TILE; b.layer.cornerRadius = 13;
    b.layer.borderWidth = 1; b.layer.borderColor = CH_TILE_BORDER.CGColor;
    [b.heightAnchor constraintEqualToConstant:44].active = YES;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIView *)statsCard {
    UIView *c = [[UIView alloc] init];
    c.backgroundColor = CH_TILE;
    c.layer.cornerRadius = 14;
    UIView *content;
    if (!(gTrackQuality && gAccCount > 0)) {
        content = [self lbl:(gTrackQuality ? @"Play a move and your accuracy + move grades appear here."
                                           : @"Move Analysis is off — turn it on below to grade your moves.")
                       size:13 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.6 alpha:1]];
    } else {
        double acc = gAccSum / gAccCount;
        UIColor *accCol = acc >= 90 ? CH_ACCENT : (acc >= 75 ? [UIColor systemYellowColor] : [UIColor systemOrangeColor]);
        UILabel *big = [self lbl:[NSString stringWithFormat:@"%.0f%%", acc] size:40 weight:UIFontWeightHeavy color:accCol];
        UILabel *cap = [self lbl:[NSString stringWithFormat:@"Accuracy · %d moves", gAccCount] size:12 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.6 alpha:1]];
        UIStackView *top = [[UIStackView alloc] initWithArrangedSubviews:@[big, cap]];
        top.axis = UILayoutConstraintAxisVertical; top.alignment = UIStackViewAlignmentLeading;

        UIStackView *breakdown = [[UIStackView alloc] init];
        breakdown.axis = UILayoutConstraintAxisVertical; breakdown.spacing = 6;
        for (int i = 0; i < Q_COUNT; i++) {
            CHPad *sym = [self chip:qSymbol(i) color:qColor(i)];
            [sym setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
            UILabel *name = [self lbl:qName(i) size:13 weight:UIFontWeightMedium color:UIColor.whiteColor];
            UIStackView *left = [[UIStackView alloc] initWithArrangedSubviews:@[sym, name]];
            left.axis = UILayoutConstraintAxisHorizontal; left.spacing = 8; left.alignment = UIStackViewAlignmentCenter;
            [left setContentHuggingPriority:250 forAxis:UILayoutConstraintAxisHorizontal];
            UILabel *cnt = [self lbl:[NSString stringWithFormat:@"%d  (%.0f%%)", gQ[i],
                                      gAccCount ? gQ[i] * 100.0 / gAccCount : 0]
                                 size:13 weight:UIFontWeightSemibold color:qColor(i)];
            cnt.textAlignment = NSTextAlignmentRight;
            [cnt setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
            UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[left, cnt]];
            row.axis = UILayoutConstraintAxisHorizontal; row.distribution = UIStackViewDistributionFill;
            [breakdown addArrangedSubview:row];
        }

        NSMutableArray *parts = [@[top, breakdown] mutableCopy];
        NSMutableString *phaseLine = [NSMutableString string];
        if (gPhaseCnt[PH_OPENING] > 0)  [phaseLine appendFormat:@"Opening %.0f%%", gPhaseSum[PH_OPENING] / gPhaseCnt[PH_OPENING]];
        if (gPhaseCnt[PH_MIDDLEGAME] > 0) [phaseLine appendFormat:@"%@Mid %.0f%%", phaseLine.length ? @"  ·  " : @"", gPhaseSum[PH_MIDDLEGAME] / gPhaseCnt[PH_MIDDLEGAME]];
        if (gPhaseCnt[PH_ENDGAME] > 0)  [phaseLine appendFormat:@"%@End %.0f%%", phaseLine.length ? @"  ·  " : @"", gPhaseSum[PH_ENDGAME] / gPhaseCnt[PH_ENDGAME]];
        if (phaseLine.length)
            [parts addObject:[self lbl:phaseLine size:12 weight:UIFontWeightMedium color:[UIColor colorWithWhite:0.6 alpha:1]]];
        if (gLastMoveQuality.length)
            [parts addObject:[self lbl:[@"Last move: " stringByAppendingString:gLastMoveQuality]
                                   size:12 weight:UIFontWeightMedium color:[UIColor colorWithWhite:0.75 alpha:1]]];
        UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:parts];
        col.axis = UILayoutConstraintAxisVertical; col.spacing = 12;
        content = col;
    }
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [c addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:c.topAnchor constant:14],
        [content.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-14],
        [content.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:14],
        [content.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-14]]];
    return c;
}

- (void)build {
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark];
    UIVisualEffectView *card = [[UIVisualEffectView alloc] initWithEffect:blur];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.layer.cornerRadius = 24; card.layer.masksToBounds = YES;
    card.contentView.backgroundColor = CH_BG;
    if (@available(iOS 11, *)) card.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    [self addSubview:card];
    _card = card;

    UIView *grab = [[UIView alloc] init];
    grab.translatesAutoresizingMaskIntoConstraints = NO;
    grab.backgroundColor = [UIColor colorWithWhite:1 alpha:0.18];
    grab.layer.cornerRadius = 2.5;
    [card.contentView addSubview:grab];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [card.contentView addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical; stack.spacing = 14;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    _stack = stack;
    _scroll = scroll;

    CGFloat bottomPad = 16;
    if (@available(iOS 11, *)) bottomPad += self.safeAreaInsets.bottom;
    CGFloat maxScroll = self.bounds.size.height * 0.85 - 22;

    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [card.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [card.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

        [grab.topAnchor constraintEqualToAnchor:card.contentView.topAnchor constant:8],
        [grab.centerXAnchor constraintEqualToAnchor:card.contentView.centerXAnchor],
        [grab.widthAnchor constraintEqualToConstant:40],
        [grab.heightAnchor constraintEqualToConstant:5],

        [scroll.topAnchor constraintEqualToAnchor:card.contentView.topAnchor constant:22],
        [scroll.leadingAnchor constraintEqualToAnchor:card.contentView.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:card.contentView.bottomAnchor],

        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-bottomPad],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-20]]];

    NSLayoutConstraint *fit = [scroll.heightAnchor constraintEqualToAnchor:stack.heightAnchor constant:bottomPad];
    fit.priority = 750; fit.active = YES;
    NSLayoutConstraint *cap = [scroll.heightAnchor constraintLessThanOrEqualToConstant:maxScroll];
    cap.priority = 1000; cap.active = YES;

    [self populate];
}

- (void)populate {
    @try {
        for (UIView *v in [_stack.arrangedSubviews copy]) { [_stack removeArrangedSubview:v]; [v removeFromSuperview]; }

        UIButton *x = [UIButton buttonWithType:UIButtonTypeSystem];
        [x setTitle:@"✕" forState:UIControlStateNormal];
        x.titleLabel.font = [UIFont systemFontOfSize:20];
        [x setTitleColor:[UIColor colorWithWhite:0.7 alpha:1] forState:UIControlStateNormal];
        [x addTarget:self action:@selector(closeTap) forControlEvents:UIControlEventTouchUpInside];
        [x setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        // hero - dark glass card, gradient knight emblem
        UIView *hero = [[UIView alloc] init];
        hero.backgroundColor = [UIColor colorWithWhite:0.07 alpha:1.0];
        hero.layer.cornerRadius = 16;
        hero.layer.borderWidth = 1;
        hero.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.07].CGColor;

        UIView *emblem = [[UIView alloc] init];
        CAGradientLayer *eg = [CAGradientLayer layer];
        eg.colors = @[(id)[UIColor colorWithRed:0.05 green:0.65 blue:0.55 alpha:1].CGColor,
                      (id)[UIColor colorWithRed:0.15 green:0.35 blue:0.80 alpha:1].CGColor];
        eg.startPoint = CGPointMake(0, 0); eg.endPoint = CGPointMake(1, 1);
        eg.frame = CGRectMake(0, 0, 84, 84);
        emblem.layer.cornerRadius = 12; emblem.layer.masksToBounds = YES;
        [emblem.layer addSublayer:eg];
        emblem.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *kn = [self lbl:@"\u265E" size:23 weight:UIFontWeightBold color:UIColor.whiteColor];
        kn.translatesAutoresizingMaskIntoConstraints = NO;
        [emblem addSubview:kn];
        [emblem.widthAnchor constraintEqualToConstant:42].active = YES;
        [emblem.heightAnchor constraintEqualToConstant:42].active = YES;
        [NSLayoutConstraint activateConstraints:@[
            [kn.centerXAnchor constraintEqualToAnchor:emblem.centerXAnchor],
            [kn.centerYAnchor constraintEqualToAnchor:emblem.centerYAnchor]]];

        UILabel *nameL = [self lbl:@"Zephyr" size:19 weight:UIFontWeightBold color:UIColor.whiteColor];
        UILabel *subL = [self lbl:@"Maia 3 79M \u00b7 Human \u00b7 Auto" size:11 weight:UIFontWeightMedium
                             color:[UIColor colorWithWhite:1 alpha:0.5]];
        UIStackView *titles = [[UIStackView alloc] initWithArrangedSubviews:@[nameL, subL]];
        titles.axis = UILayoutConstraintAxisVertical; titles.spacing = 2;

        UIButton *hx2 = [UIButton buttonWithType:UIButtonTypeSystem];
        [hx2 setTitle:@"\u2715" forState:UIControlStateNormal];
        hx2.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        [hx2 setTitleColor:[UIColor colorWithWhite:1 alpha:0.6] forState:UIControlStateNormal];
        hx2.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
        hx2.layer.cornerRadius = 14;
        [hx2 addTarget:self action:@selector(closeTap) forControlEvents:UIControlEventTouchUpInside];
        hx2.translatesAutoresizingMaskIntoConstraints = NO;

        UIView *spring = [[UIView alloc] init];
        UIStackView *heroRow = [[UIStackView alloc] initWithArrangedSubviews:@[emblem, titles, spring, hx2]];
        heroRow.axis = UILayoutConstraintAxisHorizontal;
        heroRow.alignment = UIStackViewAlignmentCenter;
        heroRow.spacing = 12;
        heroRow.translatesAutoresizingMaskIntoConstraints = NO;
        [hero addSubview:heroRow];
        [NSLayoutConstraint activateConstraints:@[
            [heroRow.leadingAnchor constraintEqualToAnchor:hero.leadingAnchor constant:14],
            [heroRow.trailingAnchor constraintEqualToAnchor:hero.trailingAnchor constant:-14],
            [heroRow.topAnchor constraintEqualToAnchor:hero.topAnchor constant:12],
            [heroRow.bottomAnchor constraintEqualToAnchor:hero.bottomAnchor constant:-12],
            [hx2.widthAnchor constraintEqualToConstant:28],
            [hx2.heightAnchor constraintEqualToConstant:28]]];
        [_stack addArrangedSubview:hero];

        UIView *dot = [[UIView alloc] init];
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        dot.backgroundColor = gEnabled ? CH_ACCENT : [UIColor systemRedColor];
        dot.layer.cornerRadius = 4;
        [dot.widthAnchor constraintEqualToConstant:8].active = YES;
        [dot.heightAnchor constraintEqualToConstant:8].active = YES;
        UILabel *status = [self lbl:(gEnabled ? @"Active" : @"Paused") size:13 weight:UIFontWeightSemibold
                                color:(gEnabled ? CH_ACCENT : [UIColor systemRedColor])];
        UILabel *meta = [self lbl:[NSString stringWithFormat:@"~%ld Elo · %@ · Playing %@",
            (long)gDepth, engineName(),
            gMyColor == 0 ? @"White" : (gMyColor == 1 ? @"Black" : @"—")] size:13
            weight:UIFontWeightSemibold color:[UIColor colorWithWhite:0.75 alpha:1]];
        UIStackView *sub = [[UIStackView alloc] initWithArrangedSubviews:@[dot, status, meta]];
        sub.axis = UILayoutConstraintAxisHorizontal; sub.spacing = 8; sub.alignment = UIStackViewAlignmentCenter;
        [_stack addArrangedSubview:sub];
        [_stack setCustomSpacing:12 afterView:hero];

        NSString *eco = ecoName();
        if (eco.length) {
            UILabel *ecoLbl = [self lbl:eco size:12 weight:UIFontWeightSemibold
                                  color:[UIColor colorWithRed:0.55 green:0.75 blue:0.95 alpha:1]];
            [_stack addArrangedSubview:ecoLbl];
            [_stack setCustomSpacing:10 afterView:sub];
        }

        UIView *stats = [self statsCard];
        [_stack addArrangedSubview:stats];

        // ---- ENGINE ----
        [_stack addArrangedSubview:[self sectionLabel:@"♞ Maia 3 79M · Human Engine"]];

        _eloValue = [self lbl:[NSString stringWithFormat:@"~%ld Elo", (long)gDepth] size:16 weight:UIFontWeightSemibold color:CH_ACCENT];
        _eloTier  = [self lbl:@"human model · rated play" size:12 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.6 alpha:1]];
        [_eloValue setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        UISlider *elo = [[UISlider alloc] init];
        elo.minimumValue = 800; elo.maximumValue = 2600; elo.value = (float)gDepth;
        elo.minimumTrackTintColor = CH_ACCENT;
        [elo addTarget:self action:@selector(depthSlide:) forControlEvents:UIControlEventValueChanged];
        [elo addTarget:self action:@selector(depthDone:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
        UIStackView *eloHdr = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self lbl:@"Strength (Elo)" size:15 weight:UIFontWeightMedium color:UIColor.whiteColor], _eloValue]];
        eloHdr.axis = UILayoutConstraintAxisHorizontal; eloHdr.distribution = UIStackViewDistributionFill;

        UIStackView *eloCol = [[UIStackView alloc] initWithArrangedSubviews:@[
            eloHdr, [self sliderRow:elo], _eloTier,
            [self lbl:@"Zephyr is humanized Stockfish — it never plays book-best every move. Lower depth plays looser and more human; higher depth climbs toward 3200+ CCRL."
                 size:11 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.5 alpha:1]]]];
        eloCol.axis = UILayoutConstraintAxisVertical; eloCol.spacing = 8;
        [_stack addArrangedSubview:[self group:eloCol]];

        // ---- DISPLAY ----
        [_stack addArrangedSubview:[self sectionLabel:@"🎨 Display"]];

        UISegmentedControl *evalSeg = [[UISegmentedControl alloc] initWithItems:@[@"Centipawn", @"Win %"]];
        evalSeg.selectedSegmentIndex = gShowWinPct ? 1 : 0; [self styleSeg:evalSeg];
        [evalSeg addTarget:self action:@selector(evalSeg:) forControlEvents:UIControlEventValueChanged];
        UISegmentedControl *thickSeg = [[UISegmentedControl alloc] initWithItems:@[@"Thin", @"Med", @"Thick"]];
        thickSeg.selectedSegmentIndex = gArrowThick < 0.85 ? 0 : (gArrowThick > 1.2 ? 2 : 1); [self styleSeg:thickSeg];
        [thickSeg addTarget:self action:@selector(thickSeg:) forControlEvents:UIControlEventValueChanged];

        _opValue = [self lbl:[NSString stringWithFormat:@"%d%%", (int)round(gArrowAlpha * 100)]
                         size:15 weight:UIFontWeightSemibold color:CH_ACCENT];
        [_opValue setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
        UISlider *op = [[UISlider alloc] init];
        op.minimumValue = 0.3; op.maximumValue = 1.0; op.value = gArrowAlpha; op.minimumTrackTintColor = CH_ACCENT;
        [op addTarget:self action:@selector(opSlide:) forControlEvents:UIControlEventValueChanged];

        UIStackView *grp = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self rowTitle:@"Evaluation" control:evalSeg], [self sep],
            [self rowTitle:@"Thickness" control:thickSeg], [self sep],
            [self rowTitle:@"Eval Bar" control:[self switchOn:gShowEvalBar sel:@selector(swEvalBar:)]], [self sep],
            [self rowTitle:@"Opacity" control:_opValue],
            [self sliderRow:op]]];
        grp.axis = UILayoutConstraintAxisVertical; grp.spacing = 12;
        [_stack addArrangedSubview:[self group:grp]];

        // ---- FEATURES ----
        [_stack addArrangedSubview:[self sectionLabel:@"✨ Features"]];

        NSMutableArray *swRows = [NSMutableArray array];
        [swRows addObject:[self rowTitle:@"Move Analysis" control:[self switchOn:gTrackQuality sel:@selector(swAnalysis:)]]];
        [swRows addObject:[self sep]];
        [swRows addObject:[self rowTitle:@"Eval Labels" control:[self switchOn:gShowEvalLabels sel:@selector(swLabels:)]]];
        [swRows addObject:[self sep]];
        [swRows addObject:[self rowTitle:@"Color by Eval" control:[self switchOn:gArrowEvalColor sel:@selector(swColor:)]]];
        UIStackView *sw = [[UIStackView alloc] initWithArrangedSubviews:swRows];
        sw.axis = UILayoutConstraintAxisVertical; sw.spacing = 14;
        [_stack addArrangedSubview:[self group:sw]];

        // ---- ENGINE SOURCE (Maia 3 79M) ----
        UISwitch *kaSwitch = [self switchOn:gKAuto sel:@selector(swKAuto:)];
        UISwitch *kbSwitch = [self switchOn:gKBook sel:@selector(swKBook:)];
        UISwitch *krSwitch = [self switchOn:gKAutoRematch sel:@selector(swKRematch:)];
        UISwitch *ahSwitch = [self switchOn:gAutoHide sel:@selector(swAutoHide:)];
        UIStackView *komRow = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self rowTitle:@"Maia Auto" control:kaSwitch],
            [self rowTitle:@"Catalan Book (full theory)" control:kbSwitch],
            [self rowTitle:@"Auto Rematch (same format)" control:krSwitch],
            [self rowTitle:@"Auto-Hide Arrows & Eval" control:ahSwitch]]];
        komRow.axis = UILayoutConstraintAxisVertical; komRow.spacing = 6;
        UIStackView *komCol = [[UIStackView alloc] initWithArrangedSubviews:@[
            komRow,
            [self sep],
            [self lbl:@"Maia 3 79M: the strongest human-move model (57% match on real games) - it stays inside its designed rating (~2600), plays the human move, and never raw engine lines. All timing, reaction and hesitation are human-pattern."
                      size:11 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.5 alpha:1]],
            [self lbl:@"Auto: the engine reads the real clocks and paces itself — thinks when the position needs it, flag mode under 10s (0.1–1.0s scaled, hard 0.1s ≤4s), never thinks 30s. Every move is engine-decided with chessv3 timing (Move to Go 20). Smart ~2s blunder punishments."
                      size:11 weight:UIFontWeightRegular color:[UIColor colorWithWhite:0.5 alpha:1]]]];
        komCol.axis = UILayoutConstraintAxisVertical; komCol.spacing = 6;
        [_stack addArrangedSubview:[self group:komCol]];

        // ---- CONTROLS ----
        [_stack addArrangedSubview:[self sectionLabel:@"🎛 Controls"]];

        [_stack addArrangedSubview:[self bigBtn:(gEnabled ? @"Pause Assistant" : @"Enable Assistant")
                                          color:(gEnabled ? [UIColor colorWithRed:0.80 green:0.26 blue:0.26 alpha:1.0] : CH_ACCENT)
                                            sel:@selector(enableTap)]];
        UIButton *prefBtn = [self smallBtn:@"Ban-Safe Preset" sel:@selector(preferredTap)];
        prefBtn.backgroundColor = [CH_ACCENT colorWithAlphaComponent:0.16];
        [prefBtn setTitleColor:CH_ACCENT forState:UIControlStateNormal];
        prefBtn.layer.borderColor = [CH_ACCENT colorWithAlphaComponent:0.45].CGColor;
        [_stack addArrangedSubview:prefBtn];
        UIStackView *copyRow = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self smallBtn:@"Copy FEN" sel:@selector(copyFenTap)],
            [self smallBtn:@"Copy PGN" sel:@selector(pgnTap)]]];
        copyRow.axis = UILayoutConstraintAxisHorizontal; copyRow.distribution = UIStackViewDistributionFillEqually; copyRow.spacing = 10;
        [_stack addArrangedSubview:copyRow];
        UIStackView *foot = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self smallBtn:@"Debug Log" sel:@selector(debugTap)],
            [self smallBtn:@"Credits" sel:@selector(creditsTap)]]];
        foot.axis = UILayoutConstraintAxisHorizontal; foot.distribution = UIStackViewDistributionFillEqually; foot.spacing = 10;
        [_stack addArrangedSubview:foot];

        [_scroll setContentOffset:CGPointZero];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSMutableString *dump = [NSMutableString string];
            for (UIView *v in _stack.arrangedSubviews) {
                [dump appendFormat:@"[%@ %@] ", NSStringFromClass([v class]), NSStringFromCGRect(v.frame)];
            }
            dbg([NSString stringWithFormat:@"PANEL LAYOUT scroll=%@ stack=%@\n%@", NSStringFromCGRect(_scroll.frame), NSStringFromCGRect(_stack.frame), dump]);
        });
    } @catch (NSException *e) {
        dbg([NSString stringWithFormat:@"PANEL ERR: %@ — %@", e.name, e.reason]);
    }
}

- (void)depthSlide:(UISlider *)s {
    int e = (int)roundf(s.value / 100.0) * 100;   // snap to 100
    _eloValue.text = [NSString stringWithFormat:@"~%d Elo%@", e, e >= 2400 ? @" ⚠️" : @""];
    _eloTier.text = @"human model · rated play";
}
- (void)depthDone:(UISlider *)s {
    NSInteger e = (NSInteger)(100.0 * lround(s.value / 100.0));   // snap to 100
    if (e < 800) e = 800; if (e > 2600) e = 2600;
    gDepth = e;
    savePrefs(); gLastFen = nil;
    dbg([NSString stringWithFormat:@"elo set to %ld (human model conditioning)", (long)gDepth]);
    if (gDepth >= 2400) {
        UIAlertController *w = [UIAlertController alertControllerWithTitle:@"⚠️ Ceiling"
            message:@"2400+ is the top of the model's human range. It still plays human moves, but wins against strong opponents start looking suspicious. 2000-2200 is the sweet spot."
            preferredStyle:UIAlertControllerStyleAlert];
        [w addAction:[UIAlertAction actionWithTitle:@"I understand" style:UIAlertActionStyleDestructive handler:nil]];
        [self.window.rootViewController presentViewController:w animated:YES completion:nil];
    }
}
- (void)evalSeg:(UISegmentedControl *)s { gShowWinPct = (s.selectedSegmentIndex == 1); savePrefs(); redrawArrows(); }
- (void)thickSeg:(UISegmentedControl *)s {
    gArrowThick = s.selectedSegmentIndex == 0 ? 0.7 : (s.selectedSegmentIndex == 2 ? 1.4 : 1.0);
    savePrefs(); redrawArrows();
}
- (void)swEvalBar:(UISwitch *)s {
    gShowEvalBar = s.on; savePrefs();
    if (!gShowEvalBar) removeEvalBar(); else updateEvalBar();
    dbg([NSString stringWithFormat:@"eval bar: %@", gShowEvalBar ? @"ON" : @"OFF"]);
}
- (void)opSlide:(UISlider *)s {
    gArrowAlpha = s.value; savePrefs(); redrawArrows();
    _opValue.text = [NSString stringWithFormat:@"%d%%", (int)round(s.value * 100)];
}
- (void)swAnalysis:(UISwitch *)s { gTrackQuality = s.on; savePrefs(); if (!s.on) resetAccuracy(); [self populate]; }
- (void)swLabels:(UISwitch *)s { gShowEvalLabels = s.on; savePrefs(); redrawArrows(); }
- (void)swKBook:(UISwitch *)s {
    gKBook = s.on;
    savePrefs();
    dbg([NSString stringWithFormat:@"catalan book: %@", gKBook ? @"ON (first 6 moves, Catalan only)" : @"off (human model from move 1)"]);
}

- (void)swKAuto:(UISwitch *)s {
    gKAuto = s.on;
    savePrefs();
    if (gKAuto) {              // fresh start: never inherit stuck state
        gLastFen = nil; gFetching = NO; gPendingFen = nil;
        gLastAutoPlayed = nil; gKSnapDelay = -1.0; gKOurMoveCount = 0;
        gLastEncoded = nil; gLastEngineFEN = nil;
    }
    if (gKAuto) kautoRematchKick();
    dbg([NSString stringWithFormat:@"maia auto: %@", gKAuto ? @"ON (human model, time-aware)" : @"off"]);
}
- (void)swKRematch:(UISwitch *)s {
    gKAutoRematch = s.on;
    savePrefs();
    if (gKAutoRematch) kautoRematchKick();
    dbg([NSString stringWithFormat:@"auto rematch: %@", gKAutoRematch ? @"ON (taps rematch after every game)" : @"off"]);
}
- (void)swAutoHide:(UISwitch *)s {
    gAutoHide = s.on;
    if (!gAutoHide) gHideArrows = NO;
    savePrefs();
    dbg([NSString stringWithFormat:@"auto-hide: %@", gAutoHide ? @"ON (arrows+eval fade after a few seconds)" : @"off"]);
}
- (void)pgnTap {
    NSString *pgn = buildPGN();
    if (!pgn.length) {
        showQualityToast(@"No game moves yet", [UIColor systemOrangeColor]);
        return;
    }
    [UIPasteboard generalPasteboard].string = pgn;
    showQualityToast(@"PGN copied", CH_ACCENT);
}
- (void)copyFenTap {
    NSString *fen = gLastFen;
    if (!fen.length) {
        showQualityToast(@"No position yet", [UIColor systemOrangeColor]);
        return;
    }
    [UIPasteboard generalPasteboard].string = fen;
    showQualityToast(@"FEN copied", CH_ACCENT);
    dbg([NSString stringWithFormat:@"copied FEN: %@", fen]);
}
- (void)preferredTap {
    gArrowAlpha   = 0.3;
    gShowWinPct   = YES;
    gArrowThick   = 0.7;
    gDepth        = 2200;         // human-model Elo
    gLastFen      = nil;
    savePrefs();
    resetAccuracy();
    dbg(@"preset: preferred (ban-safe) applied");
    showQualityToast(@"Ban-Safe Preset applied", CH_ACCENT);
    [self populate];
}
- (void)enableTap {
    gEnabled = !gEnabled; savePrefs(); if (!gEnabled) clearArrow();
    styleFloatBtn();
    [self populate];
}
- (void)debugTap {
    [self animateOut];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.32 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ showDebugLog(); });
}
- (void)creditsTap {
    [self animateOut];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.32 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ showCredits(); });
}
- (void)closeTap { [self animateOut]; }

- (void)animateIn {
    [self layoutIfNeeded];
    CGFloat h = _card.frame.size.height > 0 ? _card.frame.size.height : 420;
    _card.transform = CGAffineTransformMakeTranslation(0, h);
    [UIView animateWithDuration:0.34 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0 animations:^{
        _card.transform = CGAffineTransformIdentity;
        self.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    } completion:nil];
}
- (void)animateOut {
    CGFloat h = _card.frame.size.height > 0 ? _card.frame.size.height : 420;
    [UIView animateWithDuration:0.26 animations:^{
        _card.transform = CGAffineTransformMakeTranslation(0, h);
        self.backgroundColor = [UIColor clearColor];
    } completion:^(BOOL f) {
        [self removeFromSuperview];
        gMenuWin.hidden = YES;
        [[UIApplication sharedApplication].delegate.window makeKeyWindow];
    }];
}
@end

static void showSettingsMenu(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [CHSettingsPanel show]; });
}

static void updateFloatBtn(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gFloatBtn) return;
        [gFloatBtn setTitle:text forState:UIControlStateNormal];

        CGFloat w = (text.length > 2) ? 58 : 44;
        CGFloat h = (text.length > 2) ? 34 : 44;
        CGRect f = gFloatBtn.frame;
        gFloatBtn.frame = CGRectMake(f.origin.x, f.origin.y, w, h);
        gFloatBtn.titleLabel.font = (text.length > 2)
            ? [UIFont boldSystemFontOfSize:13]
            : [UIFont systemFontOfSize:21];
    });
}

static void showQualityToast(NSString *text, UIColor *color) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gFloatBtn || !gBtnWin) return;
        UILabel *toast = [[UILabel alloc] init];
        toast.text = text;
        toast.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        toast.textColor = [UIColor whiteColor];
        toast.numberOfLines = 1;
        toast.backgroundColor = [(color ?: [UIColor darkGrayColor]) colorWithAlphaComponent:0.94];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.layer.cornerRadius = 12;
        toast.layer.borderWidth = 1;
        toast.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.15].CGColor;
        toast.clipsToBounds = YES;
        [toast sizeToFit];
        CGFloat w = toast.bounds.size.width + 28, h = 30;
        CGPoint c = gFloatBtn.center;
        toast.frame = CGRectMake(c.x - w / 2, c.y - 44, w, h);
        toast.alpha = 0;
        [gBtnWin addSubview:toast];
        [UIView animateWithDuration:0.2 animations:^{ toast.alpha = 1; }];
        [UIView animateWithDuration:0.3 delay:1.6 options:0
            animations:^{ toast.alpha = 0; }
            completion:^(BOOL fin) { [toast removeFromSuperview]; }];
    });
}

static BOOL isBoardOnScreen(UIView *v) {
    if (!v) return NO;
    UIWindow *w = v.window;
    if (!w) return NO;
    if (v.hidden || v.alpha < 0.05) return NO;
    UIView *a = v.superview;
    for (int g = 0; a && g < 40; g++) {
        if (a.hidden || a.alpha < 0.05) return NO;
        a = a.superview;
    }
    CGRect inWin = [v convertRect:v.bounds toView:nil];
    CGRect inter = CGRectIntersection(inWin, w.bounds);
    if (CGRectIsNull(inter)) return NO;
    CGFloat ownArea = v.bounds.size.width * v.bounds.size.height;
    if (ownArea <= 1) return NO;
    CGFloat visArea = inter.size.width * inter.size.height;
    return (visArea / ownArea) > 0.5;
}

#pragma mark - Eval Bar (horizontal, above board)

static BOOL detectBoardFlipped(UIView *board);   // fwd: defined below the bar

static NSMutableArray *gEvalBarLayers = nil;

static void removeEvalBar(void) {
    for (CALayer *l in gEvalBarLayers) [l removeFromSuperlayer];
    [gEvalBarLayers removeAllObjects];
}

static void updateEvalBar(void) {
    removeEvalBar();
    UIView *board = gDrawBoard ?: gBoardView ?: gBotBoard;
    if (!gShowEvalBar || !gBarHave || !board || !board.window || !isBoardOnScreen(board)) return;

    CGFloat barH = 16;
    CGRect bF = board.bounds;
    if (bF.size.width < 60) return;
    BOOL masked = board.layer.masksToBounds;

    // horizontal bar sitting above the board, raised by an extra bar-height so
    // it never touches the top rank; falls back to an overlay pinned inside
    // the top edge if the board clips its own layer
    CGRect bar = CGRectMake(2, masked ? 3 : -(barH * 2 + 6), bF.size.width - 4, barH);

    double frac = 0.5;
    NSString *txt;
    if (gBarIsMate) {
        BOOL whiteMates = gBarMateWhite > 0;
        frac = whiteMates ? 0.95 : 0.05;
        txt = [NSString stringWithFormat:@"%@M%d", whiteMates ? @"" : @"-", abs(gBarMateWhite)];
    } else {
        double wp = evalToWinPct(gBarWhiteEval, NO, 0);
        frac = MIN(0.97, MAX(0.03, wp / 100.0));
        txt = [NSString stringWithFormat:@"%+.1f", gBarWhiteEval];
    }
    // match the board orientation: the fill ANCHOR flips (white's side of the
    // bar is on the right when flipped) but the width stays the win share,
    // so the centered label contrast needs no extra case
    BOOL flipped = detectBoardFlipped(board);
    UIColor *txtColor = frac >= 0.5 ? UIColor.blackColor : UIColor.whiteColor;

    if (!gEvalBarLayers) gEvalBarLayers = [NSMutableArray array];

    CALayer *bg = [CALayer layer];
    bg.frame = bar;
    bg.backgroundColor = [UIColor colorWithWhite:0.13 alpha:0.94].CGColor;
    bg.cornerRadius = 4;
    bg.zPosition = 10005;

    CALayer *fill = [CALayer layer];
    CGFloat fillW = MAX(2, (bar.size.width - 2) * frac);
    fill.frame = flipped
        ? CGRectMake(bar.size.width - 1 - fillW, 1, fillW, barH - 2)   // grows leftward from the right edge
        : CGRectMake(1, 1, fillW, barH - 2);                           // grows rightward from the left edge
    fill.backgroundColor = [UIColor whiteColor].CGColor;
    fill.cornerRadius = 3;
    fill.zPosition = 10006;

    CATextLayer *tl = [CATextLayer layer];
    tl.frame = bar;
    tl.string = txt;
    tl.fontSize = 11;
    tl.alignmentMode = kCAAlignmentCenter;
    tl.foregroundColor = txtColor.CGColor;
    tl.contentsScale = [UIScreen mainScreen].scale;
    tl.zPosition = 10007;

    [board.layer addSublayer:bg];
    [board.layer addSublayer:fill];
    [board.layer addSublayer:tl];
    [gEvalBarLayers addObjectsFromArray:@[bg, fill, tl]];
}

static BOOL detectBoardFlipped(UIView *board) {
    if (gForcedFlip >= 0) return gForcedFlip ? YES : NO;
    @try {
        SEL flipSel = NSSelectorFromString(@"isFlipped");
        if ([board respondsToSelector:flipSel]) {
            typedef BOOL (*BoolGetter)(id, SEL);
            return ((BoolGetter)objc_msgSend)(board, flipSel) ? YES : NO;
        }
        Ivar ivar = class_getInstanceVariable([board class], "_flipped");
        if (!ivar) ivar = class_getInstanceVariable([board class], "isFlipped");
        if (ivar) {
            ptrdiff_t offset = ivar_getOffset(ivar);
            return *(BOOL *)((char *)(__bridge void *)board + offset) ? YES : NO;
        }
    } @catch (NSException *e) {
        dbg([NSString stringWithFormat:@"flip detect err: %@", e.reason]);
    }
    return NO;
}

#pragma mark - Auto Play (synthetic touches)

static void setMyColor(NSInteger c, NSString *src) {
    if (gMyColor != c) {
        dbg([NSString stringWithFormat:@"COLOR %ld -> %ld  (%@)", (long)gMyColor, (long)c, src]);
        if (gKAuto) {
            // color just became known (or changed) — re-arm auto so the SAME
            // position is re-processed with the color known and the book
            // premove fires immediately, instead of being stuck on the
            // earlier color-less pass
            gLastFen = nil;
            gLastAutoPlayed = nil;
            gFetching = NO;
            gPendingFen = nil;
            gLastEncoded = nil;
            gLastEngineFEN = nil;
            gKOurMoveCount = 0;
            gKSnapDelay = -1.0;
        }
    }
    gMyColor = c;
}


static NSMutableArray *gFakeTouches = nil;

static NSMutableSet *sDumpedClasses = nil;

static void dumpMoveSelectors(id obj, NSString *tag) {
    if (!obj) return;
    Class c = object_getClass(obj);
    if (!c) return;
    if (!sDumpedClasses) sDumpedClasses = [NSMutableSet set];
    NSString *key = [tag stringByAppendingString:NSStringFromClass(c)];
    if ([sDumpedClasses containsObject:key]) return;
    [sDumpedClasses addObject:key];

    NSArray *keywords = @[@"move", @"play", @"tap", @"touch", @"piece",
                          @"select", @"square", @"drag", @"click", @"perform"];
    unsigned int n = 0;
    Method *methods = class_copyMethodList(c, &n);
    if (methods) {
        NSMutableArray *hits = [NSMutableArray array];
        for (unsigned int i = 0; i < n && hits.count < 50; i++) {
            NSString *name = NSStringFromSelector(method_getName(methods[i]));
            NSString *lower = name.lowercaseString;
            for (NSString *k in keywords) {
                if ([lower containsString:k]) { [hits addObject:name]; break; }
            }
        }
        free(methods);
        if (hits.count)
            dbg([NSString stringWithFormat:@"DUMP[%@] %@ (%lu): %@", tag, NSStringFromClass(c),
                 (unsigned long)hits.count, [hits componentsJoinedByString:@", "]]);
    }

    Class meta = object_getClass(c);
    unsigned int cn = 0;
    Method *cmethods = class_copyMethodList(meta, &cn);
    if (cmethods) {
        NSMutableArray *hits = [NSMutableArray array];
        for (unsigned int i = 0; i < cn && hits.count < 30; i++) {
            NSString *name = NSStringFromSelector(method_getName(cmethods[i]));
            NSString *lower = name.lowercaseString;
            for (NSString *k in keywords) {
                if ([lower containsString:k]) { [hits addObject:name]; break; }
            }
        }
        free(cmethods);
        if (hits.count)
            dbg([NSString stringWithFormat:@"DUMP[%@] +(%@): %@", tag,
                 NSStringFromClass(c), [hits componentsJoinedByString:@", "]]);
    }
}



// ---------------------------------------------------------------------------
// Catalan book — kept ONLY for move grading ("Book" category). Nothing here
// plays moves; the assistant is arrows-only.
// ---------------------------------------------------------------------------
// White repertoire lines, alternating white/black uci from move 1. When the
// opponent steps off the line, the engine takes over.
// The ONE repertoire: the Catalan, for both colors, always. As White: the
// Catalan main lines. As Black: the solid defenses with the same Catalan-ish
// piece structure (QGD-Be7/Slav vs 1.d4, Caro-Kann/Berlin vs 1.e4), picked
// automatically from the opponent's first move.
static NSArray<NSArray<NSString *> *> *bookLinesFor(NSString *vsFirst) {
    if (gMyColor == 1) {
        NSArray *blackVsD4 = @[
            // 1.d4 d5 2.c4 e6 3.Nc3 Nf6 4.Nf3 Be7
            @[@"d2d4", @"d7d5", @"c2c4", @"e7e6", @"b1c3", @"g8f6",
              @"g1f3", @"f8e7"],
            // 1.d4 d5 2.c4 c6 3.Nf3 Nf6 4.Nc3 a6
            @[@"d2d4", @"d7d5", @"c2c4", @"c7c6", @"g1f3", @"g8f6",
              @"b1c3", @"a7a6"],
        ];
        NSArray *blackVsE4 = @[
            // 1.e4 c6 2.d4 d5 3.Nc3 dxe4 4.Nxe4 Bf5 5.Nf3 e6
            @[@"e2e4", @"c7c6", @"d2d4", @"d7d5", @"b1c3", @"d5e4",
              @"c3e4", @"c8f5", @"g1f3", @"e7e6"],
            // 1.e4 e5 2.Nf3 Nc6 3.Bb5 Nf6
            @[@"e2e4", @"e7e5", @"g1f3", @"b8c6", @"f1b5", @"g8f6"],
        ];
        // Position-based matching picks the right defense automatically —
        // hand back both sets (no reliance on any recorded move list).
        return [blackVsD4 arrayByAddingObjectsFromArray:blackVsE4];
    }

    return @[
        // 1.d4 Nf6 2.c4 e6 3.g3 d5 4.Bg2 Be7 5.Nf3 O-O 6.O-O
        @[@"d2d4", @"g8f6", @"c2c4", @"e7e6", @"g2g3", @"d7d5",
          @"f1g2", @"f8e7", @"g1f3", @"e8g8", @"e1g1"],
        // 1.d4 Nf6 2.c4 e6 3.g3 d5 4.Bg2 dxc4 5.Nf3
        @[@"d2d4", @"g8f6", @"c2c4", @"e7e6", @"g2g3", @"d7d5",
          @"f1g2", @"d5c4", @"g1f3", @"b8d7", @"e1g1"],
        // 1.d4 Nf6 2.c4 e6 3.g3 Bb4+ 4.Bd2 Be7 5.Bg2 O-O 6.Nf3 d5 7.O-O
        @[@"d2d4", @"g8f6", @"c2c4", @"e7e6", @"g2g3", @"f8b4",
          @"c1d2", @"b4e7", @"f1g2", @"e8g8", @"g1f3", @"d7d5", @"e1g1"],
        // 1.d4 Nf6 2.c4 e6 3.Nf3 d5 4.g3 Be7 5.Bg2 O-O 6.O-O
        @[@"d2d4", @"g8f6", @"c2c4", @"e7e6", @"g1f3", @"d7d5",
          @"g2g3", @"f8e7", @"f1g2", @"e8g8", @"e1g1"],
        // 1.d4 Nf6 2.c4 d5 3.g3 e6 4.Bg2 Be7 5.Nf3 O-O 6.O-O
        @[@"d2d4", @"g8f6", @"c2c4", @"d7d5", @"g2g3", @"e7e6",
          @"f1g2", @"f8e7", @"g1f3", @"e8g8", @"e1g1"],
    ];
}

// Next book move for us, or nil if the opening auto is done / opponent left book.
// Works for both colors: for White our moves sit on even indexes, for Black on
// odd ones; the black book picks its defense from the opponent's first move.
// --- chessv3-style hash book (zobrist key -> move) ---
static uint64_t bseed = 1070372ULL;
static uint64_t brand64(void) {
    bseed ^= bseed >> 12;
    bseed ^= bseed << 25;
    bseed ^= bseed >> 27;
    return bseed * 2685821657736338717ULL;
}
static uint64_t zP[12][64];
static uint64_t zSideK, zCK[4];
static BOOL zInit = NO;
static void zInitOnce(void) {
    if (zInit) return;
    for (int p = 0; p < 12; p++)
        for (int sq = 0; sq < 64; sq++)
            zP[p][sq] = brand64();
    zSideK = brand64();
    for (int i = 0; i < 4; i++) zCK[i] = brand64();
    zInit = YES;
}

// key = piece placement + side to move + castling rights (ep excluded on
// both sides of the pipeline - no ep captures exist in the book lines)
static uint64_t bookKeyFromFEN(NSString *fen) {
    zInitOnce();
    NSArray *parts = [fen componentsSeparatedByString:@" "];
    if (parts.count < 4) return 0;
    NSString *pl = parts[0], *sd = parts[1], *cas = parts[2];
    uint64_t k = 0;
    int rank = 7, file = 0;
    for (NSUInteger i = 0; i < pl.length; i++) {
        unichar ch = [parts[0] characterAtIndex:i];
        if (ch == '/') { rank--; file = 0; continue; }
        if (ch >= '1' && ch <= '8') { file += (ch - '0'); continue; }
        static const char *order = "PNBRQKpnbrqk";
        const char *q = strchr(order, (char)ch);
        if (!q || rank < 0 || rank > 7 || file > 7) return 0;
        k ^= zP[q - order][rank * 8 + file];
        file++;
    }
    if ([sd isEqualToString:@"b"]) k ^= zSideK;
    for (NSUInteger i = 0; i < cas.length; i++) {
        unichar ch = [cas characterAtIndex:i];
        if (ch == 'K') k ^= zCK[0];
        if (ch == 'Q') k ^= zCK[1];
        if (ch == 'k') k ^= zCK[2];
        if (ch == 'q') k ^= zCK[3];
    }
    return k;
}

static NSString *polyBookMove(NSString *fen) {
    if (gMyColor != 0 && gMyColor != 1) return nil;
    uint64_t k = bookKeyFromFEN(fen);
    if (!k) return nil;
    int best = -1;
    unsigned short bw = 0;
    for (int i = 0; i < BOOK_COUNT; i++) {
        if (kBookKeys[i] == k && kBookWeights[i] > bw) { bw = kBookWeights[i]; best = i; }
    }
    if (best < 0) return nil;
    int to = kBookMoves[best] & 63, from = (kBookMoves[best] >> 6) & 63;
    int promo = (kBookMoves[best] >> 12) & 7;
    char mv[8];
    mv[0] = (char)('a' + from % 8); mv[1] = (char)('1' + from / 8);
    mv[2] = (char)('a' + to % 8);   mv[3] = (char)('1' + to / 8);
    mv[4] = 0; mv[5] = 0;
    if (promo) { const char *pc = " nbrq"; mv[4] = pc[promo]; }
    return [NSString stringWithUTF8String:mv];
}

// --- tiny board simulator: match the CURRENT position against each book line ---
static void ksimSetup(char b[8][8]) {
    static const char *rows[8] = {
        "rnbqkbnr", "pppppppp", "........", "........",
        "........", "........", "PPPPPPPP", "RNBQKBNR"
    };
    for (int r = 0; r < 8; r++)
        for (int f = 0; f < 8; f++)
            b[r][f] = (rows[r][f] == '.') ? 0 : rows[r][f];
}

static void ksimApply(char b[8][8], NSString *mv) {
    if (mv.length < 4) return;
    int ff = [mv characterAtIndex:0] - 'a';
    int fr = [mv characterAtIndex:1] - '1';
    int tf = [mv characterAtIndex:2] - 'a';
    int tr = [mv characterAtIndex:3] - '1';
    if (ff < 0 || ff > 7 || fr < 0 || fr > 7 || tf < 0 || tf > 7 || tr < 0 || tr > 7) return;
    char p = b[fr][ff];
    if (!p) return;
    b[fr][ff] = 0;
    b[tr][tf] = p;
    // castling: king moves two files -> bring the rook over
    if ((p == 'K' || p == 'k') && (tf - ff == 2 || ff - tf == 2)) {
        int rf = (tf == 6) ? 7 : 0, rt = (tf == 6) ? 5 : 3;
        b[tr][rt] = b[fr][rf];
        b[fr][rf] = 0;
    }
}

static NSString *ksimPlacement(char b[8][8]) {
    NSMutableString *pl = [NSMutableString string];
    for (int r = 7; r >= 0; r--) {
        int empty = 0;
        for (int f = 0; f < 8; f++) {
            char ch = b[r][f];
            if (!ch) { empty++; }
            else {
                if (empty) { [pl appendFormat:@"%d", empty]; empty = 0; }
                [pl appendFormat:@"%c", ch];
            }
        }
        if (empty) [pl appendFormat:@"%d", empty];
        if (r > 0) [pl appendString:@"/"];
    }
    return pl;
}

// Next book move for us, or nil if off book / line finished.
// Position-based: simulates every line from the startpos and compares the
// resulting piece placement with the CURRENT board — no move history needed,
// works even when the page never exposes its move list. If the opponent
// stepped off the line (a trick), no line matches and the engine takes over.
static NSString *bookNextMove(NSString *fen) {
    if (gMyColor != 0 && gMyColor != 1) return nil;
    if (fen.length < 20) return nil;
    NSString *polyMv = polyBookMove(fen);
    if (polyMv.length >= 4) return polyMv;   // chessv3-style hash hit
    NSString *cur = [[[fen componentsSeparatedByString:@" "] firstObject] copy];
    if (!cur.length) return nil;
    int oursParity = (gMyColor == 0) ? 0 : 1;    // white plies = even

    NSArray *lines = bookLinesFor(nil);
    if (!lines.count) return nil;

    for (NSArray *line in lines) {
        char b[8][8];
        ksimSetup(b);
        int plies = (int)line.count;
        for (int k = 0; ; k++) {
            if (k % 2 == oursParity && [ksimPlacement(b) isEqualToString:cur]) {
                if (k >= plies) return nil;      // line finished — engine takes over
                return line[k];
            }
            if (k >= plies) break;
            ksimApply(b, line[k]);
        }
    }
    return nil;
}

// Reconstruct the uci move the user played by diffing the board before and
// after their move (needed because nothing records it when autoplay is off).
static void fenBoardParse(NSString *fen, char bd[64]) {
    for (int i = 0; i < 64; i++) bd[i] = 0;
    if (!fen.length) return;
    NSString *pl = [[fen componentsSeparatedByString:@" "] firstObject];
    int rank = 7, file = 0;
    for (NSUInteger i = 0; i < pl.length; i++) {
        unichar ch = [pl characterAtIndex:i];
        if (ch == '/') { rank--; file = 0; continue; }
        if (ch >= '1' && ch <= '8') { file += ch - '0'; continue; }
        if (rank >= 0 && rank < 8 && file >= 0 && file < 8) bd[rank * 8 + file] = (char)ch;
        file++;
    }
}

static NSString *inferPlayedMove(NSString *beforeFen, NSString *afterFen) {
    if (!beforeFen.length || !afterFen.length) return nil;
    char a[64], b[64];
    fenBoardParse(beforeFen, a);
    fenBoardParse(afterFen, b);

    // mover = the side NOT to move in afterFen
    BOOL afterBlack = ([afterFen rangeOfString:@" b "].location != NSNotFound);
    BOOL moverWhite = afterBlack;

    int gone[4] = {-1,-1,-1,-1}, got[4] = {-1,-1,-1,-1}, ng = 0, nt = 0;
    for (int i = 0; i < 64; i++) {
        char pa = a[i], pb = b[i];
        if (pa == pb) continue;
        BOOL paMover = pa && ((moverWhite && isupper((unsigned char)pa)) || (!moverWhite && islower((unsigned char)pa)));
        BOOL pbMover = pb && ((moverWhite && isupper((unsigned char)pb)) || (!moverWhite && islower((unsigned char)pb)));
        if (paMover && !pbMover) { if (ng < 4) gone[ng++] = i; }           // our piece left
        else if (pbMover && !paMover) { if (nt < 4) got[nt++] = i; }       // our piece arrived
        // enemy pieces vanishing (capture / en-passant victim) don't need tracking
    }
    if (ng == 0 || nt == 0 || ng > 2 || nt > 2) return nil;

    int fromSq, toSq; char promo = 0;
    if (ng == 2 && nt == 2) {
        // castling: from = king square, to = king's new square
        int kg = -1, kt = -1;
        for (int k = 0; k < 2; k++) {
            if ((moverWhite && a[gone[k]] == 'K') || (!moverWhite && a[gone[k]] == 'k')) kg = gone[k];
            if ((moverWhite && b[got[k]]  == 'K') || (!moverWhite && b[got[k]]  == 'k')) kt = got[k];
        }
        if (kg < 0 || kt < 0) return nil;
        fromSq = kg; toSq = kt;
    } else if (ng == 1 && nt == 1) {
        fromSq = gone[0]; toSq = got[0];
        // promotion: pawn became a different piece on the target square
        char fp = a[fromSq], tp = b[toSq];
        if ((fp == 'P' || fp == 'p') && tp && toupper((unsigned char)tp) != toupper((unsigned char)fp)
            && (toSq >> 3) == (moverWhite ? 7 : 0))
            promo = (char)tolower((unsigned char)tp);
    } else {
        return nil;
    }

    char u[8];
    u[0] = 'a' + (fromSq & 7);  u[1] = '1' + (fromSq >> 3);
    u[2] = 'a' + (toSq & 7);    u[3] = '1' + (toSq >> 3);
    u[4] = promo; u[5] = '\0';
    if (!promo) u[4] = '\0';
    return [NSString stringWithUTF8String:u];
}

static int fenSideToMove(NSString *fen) {
    NSArray *parts = [fen componentsSeparatedByString:@" "];
    if (parts.count < 2) return -1;
    NSString *f = [parts[1] lowercaseString];
    if ([f isEqualToString:@"b"]) return 1;
    if ([f isEqualToString:@"w"]) return 0;
    return -1;
}

// ===== Maia Auto — plays the human-model pick, time-aware =====

static UITouch *chAcquireFakeTouch(void) {
    if (!gFakeTouches) gFakeTouches = [NSMutableArray array];
    UITouch *t = gFakeTouches.firstObject;
    if (!t) {
        t = [[UITouch alloc] init];
        [gFakeTouches addObject:t];
    }
    return t;
}

static void chSetKvc(id obj, NSString *key, id val) {
    @try {
        [obj setValue:val forKey:key];
    } @catch (NSException *e) {
        static NSMutableSet *sWarnedKeys = nil;
        if (!sWarnedKeys) sWarnedKeys = [NSMutableSet set];
        if (![sWarnedKeys containsObject:key]) {
            [sWarnedKeys addObject:key];
            dbg([NSString stringWithFormat:@"autoplay: UITouch key '%@' unsupported, skipped", key]);
        }
    }
}

static void chFakeTouchFire(CGPoint ptInWin, UIWindow *win, UITouchPhase phase) {
    @try {
        UITouch *touch = chAcquireFakeTouch();
        chSetKvc(touch, @"_phase", @(phase));
        chSetKvc(touch, @"_locationInWindow", [NSValue valueWithCGPoint:ptInWin]);
        chSetKvc(touch, @"_tapCount", @1);
        chSetKvc(touch, @"_timestamp", @(NSDate.date.timeIntervalSince1970));
        chSetKvc(touch, @"_window", win);

        UIView *target = [win hitTest:ptInWin withEvent:nil] ?: win;
        chSetKvc(touch, @"_view", target);

        static UIEvent *sCarrierEvent = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ sCarrierEvent = [[UIEvent alloc] init]; });

        NSSet *touches = [NSSet setWithObject:touch];
        switch (phase) {
            case UITouchPhaseBegan:
                [target touchesBegan:touches withEvent:sCarrierEvent];
                break;
            case UITouchPhaseMoved:
                [target touchesMoved:touches withEvent:sCarrierEvent];
                break;
            case UITouchPhaseCancelled:
                [target touchesCancelled:touches withEvent:sCarrierEvent];
                break;
            default:
                [target touchesEnded:touches withEvent:sCarrierEvent];
                break;
        }
    } @catch (NSException *e) {
        dbg([NSString stringWithFormat:@"autoplay touch err: %@", e.reason]);
    }
}

static BOOL playMoveOnBoard(NSString *uci, NSString *fenSnap, UIView *preferredBoard) {
    if (!gEnabled || !gKAuto) return NO;
    if (![fenSnap isEqualToString:gLastFen]) return NO;

    UIView *board = preferredBoard;
    if (!board || !board.window || !isBoardOnScreen(board)) {
        board = gDrawBoard ?: gBoardView ?: gBotBoard;
    }
    if (!board || !board.window || !isBoardOnScreen(board)) { dbg(@"autoplay: no board"); return NO; }

    int fromSq = 0, toSq = 0;
    if (!parseMoveUCI(uci, &fromSq, &toSq)) { dbg(@"autoplay: bad move"); return NO; }

    BOOL flipped = detectBoardFlipped(board);
    UIWindow *win = board.window;

    CGPoint fromLocal = squareToPoint(fromSq, board.bounds, flipped);
    CGPoint toLocal   = squareToPoint(toSq,   board.bounds, flipped);

    BOOL promo = uci.length > 4;
    int qSq = -1;
    if (promo) {
        int mover = fenSideToMove(fenSnap);
        if (mover < 0) mover = gSide;
        qSq = (mover == 1) ? toSq + 8 : toSq - 8;
        if (qSq < 0 || qSq > 63) qSq = toSq;
    }

    dbg([NSString stringWithFormat:@"autoplay: %@", uci]);
    showQualityToast(@"Auto Play", CH_ACCENT);

    // recompute screen coordinates at fire time: the board can scroll or
    // relayout between now and the tap, and stale rects tap the wrong square.
    // The move itself is sent as a real DRAG (began -> moved steps -> ended):
    // the board only completes a move for a drag gesture — tap-tap just
    // selects the piece and never moves it.
    __weak UIView *weakBoard = board;
    __weak UIWindow *weakWin = win;
    void (^fireAt)(CGPoint, CGPoint) = ^(CGPoint from, CGPoint to) {
        UIView *b = weakBoard;
        UIWindow *w = weakWin ?: b.window;
        if (!b || !w) return;
        CGRect wr = [b convertRect:b.bounds toView:nil];
        CGPoint a = CGPointMake(wr.origin.x + from.x, wr.origin.y + from.y);
        CGPoint z = CGPointMake(wr.origin.x + to.x,   wr.origin.y + to.y);
        chFakeTouchFire(a, w, UITouchPhaseBegan);
        // enough steps and time for the board to recognize a real drag
        const int steps = gKFastDrag ? 4 : 7;
        const double stepGap = gKFastDrag ? 0.016 : 0.020;
        const double endAt = gKFastDrag ? 0.08 : 0.16;
        for (int i = 1; i <= steps; i++) {
            CGFloat t = (CGFloat)i / steps;
            CGPoint p = CGPointMake(a.x + (z.x - a.x) * t, a.y + (z.y - a.y) * t);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(stepGap * i * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                chFakeTouchFire(p, w, UITouchPhaseMoved);
            });
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(endAt * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            chFakeTouchFire(z, w, UITouchPhaseEnded);
        });
    };

    fireAt(fromLocal, toLocal);
    if (promo) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CGPoint qLocal = squareToPoint(qSq, board.bounds, flipped);
            fireAt(qLocal, qLocal);
        });
    }
    return YES;
}


#pragma mark - Clock reader (auto play bot)

// "5:23" / "1:02:11" / "0:09.3" / "37" -> seconds, or -1 if not a clock
static double clockTextToSeconds(NSString *txt) {
    if (!txt) return -1;
    NSString *t = [txt stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (t.length < 1 || t.length > 9) return -1;
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"^(\\d{1,2}):(\\d{2})(?::(\\d{2}))?(?:\\.\\d)?$"
        options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:t options:0 range:NSMakeRange(0, t.length)];
    if (m) {
        long a = (long)[t substringWithRange:[m rangeAtIndex:1]].integerValue;
        long b = (long)[t substringWithRange:[m rangeAtIndex:2]].integerValue;
        long c = ([m rangeAtIndex:3].location == NSNotFound)
            ? -1 : (long)[t substringWithRange:[m rangeAtIndex:3]].integerValue;
        return (c >= 0) ? (a * 3600.0 + b * 60.0 + c) : (a * 60.0 + b);
    }
    NSRegularExpression *re2 = [NSRegularExpression
        regularExpressionWithPattern:@"^\\d{1,2}$" options:0 error:nil];
    if ([re2 firstMatchInString:t options:0 range:NSMakeRange(0, t.length)]) return t.doubleValue;
    // chess.com bullet: under 20s the clock shows tenths ("9.8", "15.2")
    NSRegularExpression *re3 = [NSRegularExpression
        regularExpressionWithPattern:@"^\\d{1,3}\\.\\d$" options:0 error:nil];
    if ([re3 firstMatchInString:t options:0 range:NSMakeRange(0, t.length)]) return t.doubleValue;
    return -1;
}

// Scan the view hierarchy around the board for two clock labels.
// Chess.com puts the player's own clock at the bottom, opponent at the top.
static void readClocks(UIView *board, double *outMine, double *outOpp) {
    if (outMine) *outMine = -1;
    if (outOpp)  *outOpp  = -1;
    if (!board || !board.window) return;

    NSMutableArray *stack = [NSMutableArray arrayWithObject:board.window];
    double topSecs = -1, botSecs = -1;
    double topDist = 1e9, botDist = 1e9;
    CGFloat boardH = board.bounds.size.height;
    if (boardH < 8) return;

    int guard = 0;
    while (stack.count && guard++ < 600) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if (!v) continue;
        for (UIView *s in v.subviews) {
            if ([s isKindOfClass:[UILabel class]]) {
                UILabel *l = (UILabel *)s;
                double secs = clockTextToSeconds(l.text);
                if (secs < 0 || secs > 7200) continue;
                CGPoint c = [l convertPoint:CGPointMake(CGRectGetMidX(l.bounds), CGRectGetMidY(l.bounds))
                                     toView:board];
                if (c.y < -8) {                       // above the board
                    double d = -c.y;
                    if (d < topDist) { topDist = d; topSecs = secs; }
                } else if (c.y > boardH + 8) {        // below the board
                    double d = c.y - boardH;
                    if (d < botDist) { botDist = d; botSecs = secs; }
                }
            }
            if (s.subviews.count) [stack addObject:s];
        }
    }
    if (outMine) *outMine = botSecs;  // own clock is at the bottom of the screen
    if (outOpp)  *outOpp  = topSecs;
}


static void chPlayStep(NSString *mv, NSString *fen, UIView *board, int tries);

static void chPlayStep(NSString *mv, NSString *fen, UIView *board, int tries) {
    if (!gKAuto || !gEnabled) return;
    if (![fen isEqualToString:gLastFen]) return;                    // game moved on
    if (gMyColor < 0 || fenSideToMove(fen) != gMyColor) return;     // not our turn

    BOOL tapsAlreadySent = [gLastAutoPlayed isEqualToString:fen];
    if (!tapsAlreadySent) {
        BOOL ok = playMoveOnBoard(mv, fen, board);
        if (!ok) {
            if (tries < 100) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.17 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ chPlayStep(mv, fen, board, tries + 1); });
            } else {
                dbg([NSString stringWithFormat:@"autoplay: failed to play %@ - refetching so the model can pick a legal move", mv]);
                // never jam: invalidate the snapshot so the FEN watcher refires
                // and the model (which only plays legal moves) takes the turn
                gLastFen = nil; gLastAutoPlayed = nil; gFetching = NO;
                fetchMove(fen);
            }
            return;
        }
        gLastAutoPlayed = [fen copy];
    }

    // verify the move actually landed: wait long enough for the drag to finish
    // and the board to update before deciding it failed
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.90 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!gKAuto || !gEnabled) return;
        if (![fen isEqualToString:gLastFen]) return;                  // advanced — done
        if (gMyColor < 0 || fenSideToMove(fen) != gMyColor) return;   // move registered
        if (![gLastAutoPlayed isEqualToString:fen]) return;           // another attempt owns it
        if (tries >= 8) {
            dbg([NSString stringWithFormat:@"autoplay: %@ never landed, giving up", mv]);
            return;
        }
        gLastAutoPlayed = nil;
        dbg([NSString stringWithFormat:@"autoplay: %@ didn't land, replaying (try %d)", mv, tries]);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ chPlayStep(mv, fen, board, tries + 1); });
    });
}

static void playMoveAttempt(NSString *mv, NSString *fen, UIView *board, double delay) {
    if (delay < 0.0) delay = 0.0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ chPlayStep(mv, fen, board, 0); });
}

#pragma mark - Auto Rematch (auto-tap the rematch button after the game)

static void kautoRematchLoop(void);

static void kautoRematchTap(UIView *v) {
    UIWindow *w = v.window;
    if (!w) return;
    CGRect r = [v convertRect:v.bounds toView:nil];
    CGPoint c = CGPointMake(r.origin.x + r.size.width / 2.0, r.origin.y + r.size.height / 2.0);
    chFakeTouchFire(c, w, UITouchPhaseBegan);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ chFakeTouchFire(c, w, UITouchPhaseEnded); });
}

static BOOL gKRematchLoopActive = NO;   // single-flight: never two scan loops
static NSDate *gKLastRematchTap = nil;  // cooldown so a stray tap can't machine-gun

static void kautoRematchScan(void) {
    if (!gKAutoRematch || !gEnabled) return;
    if (!gLastFen.length) return;   // only act once we've been inside a game
    if (gKLastRematchTap && [gKLastRematchTap timeIntervalSinceNow] > -10.0) return;
    UIWindow *win = [UIApplication sharedApplication].keyWindow;
    if (!win) return;
    UIButton *found = nil;
    NSMutableArray<UIView *> *stk = [NSMutableArray arrayWithObject:win];
    while (stk.count && !found) {
        UIView *v = stk.lastObject; [stk removeLastObject];
        if ([v isKindOfClass:[UIButton class]]) {
            UIButton *b = (UIButton *)v;
            NSString *t = [b titleForState:UIControlStateNormal] ?: @"";
            NSString *a = b.accessibilityLabel ?: @"";
            NSString *s = [[t stringByAppendingString:@" "] stringByAppendingString:a].lowercaseString;
            // tap REMATCH first (same opponent, same format); otherwise start
            // a new game in the same format (the post-game "NEW" button)
            if ([s containsString:@"rematch"] ||
                [s isEqualToString:@"new "] || [s hasPrefix:@"new "] ||
                [s containsString:@"new game"] || [s containsString:@"play again"])
                found = b;
        }
        if (!found) for (UIView *sub in v.subviews) [stk addObject:sub];
    }
    if (found && found.enabled && found.window) {
        gKLastRematchTap = [NSDate date];
        dbg(@"kauto: game over - tapping REMATCH / NEW (same format)");
        kautoRematchTap(found);
    }
}

static void kautoRematchLoop(void) {
    if (!gKAutoRematch || !gEnabled) { gKRematchLoopActive = NO; return; }
    gKRematchLoopActive = YES;
    kautoRematchScan();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ kautoRematchLoop(); });
}

static void kautoRematchKick(void) {
    if (!gKAutoRematch || !gEnabled || gKRematchLoopActive) return;
    gKRematchLoopActive = YES;   // claim now: a second kick can never double-start the loop
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ kautoRematchLoop(); });
}

// Maia Auto: plays the human-model pick automatically.
// Timing follows ChessBotX "Play by time" style: remaining clock is
// allocated over an estimated remaining-move forecast (easy/hard variation,
// format-aware floors). Flag band still snaps fast. No fixed short cap.

// ChessBotX-style "Play by time" allocation.
// Remaining clock is distributed over an estimated number of moves left
// (starts ~40-50, shrinks as the game progresses). Easy moves (opening /
// book / recapture-like) take a smaller share; hard / complex moves take
// a larger share. Absolute floors and ceilings keep each format feeling
// human while never flagging ourselves.
static double kautoFormatDelay(double mine, double peak, BOOL easy, BOOL hard) {
    BOOL bullet = (peak > 0 && peak < 20);
    BOOL blitz  = (peak >= 20 && peak < 90);
    BOOL rapid  = (peak >= 90 && peak < 360);
    // classical = 360s+

    // Estimated moves still to play (ChessBotX / typical engine forecast).
    // Opening phase burns fewer "thinking" moves; endgame tightens the forecast.
    int movesLeft = 40;
    if (gKOurMoveCount < 8)       movesLeft = 45 - (int)gKOurMoveCount;   // early: more ahead
    else if (gKOurMoveCount < 25) movesLeft = 35 - (int)(gKOurMoveCount / 2);
    else                          movesLeft = MAX(8, 20 - (int)(gKOurMoveCount / 4));
    if (movesLeft < 6) movesLeft = 6;

    double base = 0.0;
    if (mine > 1.0) {
        // Include a rough future-increment estimate if peak suggests one
        // (peak is the highest clock seen; if it grew, there is increment).
        double incGuess = 0.0;
        if (gKPeakMine > 0 && mine > gKPeakMine * 0.85) {
            // crude: if we still have most of the peak, assume small increment
            incGuess = (gKPeakMine > 180) ? 5.0 : (gKPeakMine > 60) ? 2.0 : 0.5;
        }
        base = (mine + incGuess * movesLeft * 0.4) / (double)movesLeft;
    } else {
        // no clock: fall back to format typicals
        if (bullet)      base = 1.2;
        else if (blitz)  base = 6.0;
        else if (rapid)  base = 18.0;
        else             base = 45.0;
    }

    // Multipliers (random within band so it never looks robotic)
    // Wider bands + occasional outliers for more human irregularity
    double multLo, multHi;
    if (easy) {
        multLo = 0.25; multHi = 0.85;          // book / obvious — sometimes very quick
    } else if (hard) {
        multLo = 1.2;  multHi = 3.2;           // complex / critical — can stare longer
    } else {
        multLo = 0.55; multHi = 1.65;          // normal
    }
    double mult = multLo + (arc4random_uniform(1000) / 1000.0) * (multHi - multLo);
    // 8% chance of an extra "hmm" outlier on non-easy moves
    if (!easy && (arc4random_uniform(100) < 8)) {
        mult *= 1.4 + (arc4random_uniform(1000) / 1000.0) * 0.8;  // 1.4-2.2x extra
    }
    double d = base * mult;

    // Format-specific absolute floors & soft ceilings (human ranges)
    double floorT, ceilT;
    if (bullet) {
        floorT = easy ? 0.4 : (hard ? 1.5 : 0.7);
        ceilT  = easy ? 2.5 : (hard ? 8.0 : 4.5);
    } else if (blitz) {
        floorT = easy ? 1.5 : (hard ? 6.0 : 3.0);
        ceilT  = easy ? 8.0 : (hard ? 25.0 : 14.0);
    } else if (rapid) {
        floorT = easy ? 4.0 : (hard ? 15.0 : 8.0);
        ceilT  = easy ? 18.0 : (hard ? 60.0 : 35.0);
    } else { // classical
        floorT = easy ? 8.0 : (hard ? 25.0 : 12.0);
        ceilT  = easy ? 30.0 : (hard ? 120.0 : 70.0);
    }
    if (d < floorT) d = floorT;
    if (d > ceilT)  d = ceilT;

    // Hard safety: never spend more than ~35% of remaining on one move
    // (engines typically stay under 20-30% except in critical positions)
    if (mine > 3.0) {
        double maxShare = hard ? 0.40 : 0.28;
        if (d > mine * maxShare) d = mine * maxShare;
    }
    // Absolute minimum so it never looks like a 0.1s robot outside flag mode
    // Slightly higher + tiny jitter so easy moves don't cluster too tightly
    if (d < 0.42) d = 0.42 + (arc4random_uniform(1000) / 1000.0) * 0.15;

    return d;
}

static void tryAutoPlay(NSString *bestmove, NSString *fenSnap, UIView *preferredBoard) {
    if (!gKAuto || !gEnabled) return;
    if (gPuzzleCtx) return;
    if (bestmove.length < 4) return;
    if (!fenSnap.length || [fenSnap isEqualToString:gLastAutoPlayed]) return;
    if (gMyColor < 0) { dbg(@"kauto: color unknown, skip"); return; }
    int snapSide = fenSideToMove(fenSnap);
    if (snapSide < 0 || snapSide != gMyColor) return;
    // move count is incremented only after we decide to play (below)

    gKOurMoveCount++;   // count only when we actually intend to play

    // instant recapture: one-shot exact snap delay (flat 0.1s take-back;
    // only the blunder punisher uses the long 2s reaction)
    if (gKSnapDelay >= 0) {
        double d = gKSnapDelay; gKSnapDelay = -1.0;
        // only true flag/recapture snaps use the fast drag; tempo stays normal
        gKFastDrag = (d <= 0.22);
        gKBlunderPunish = NO;   // one-shot: never let a stale punish freeze the NEXT move
        dbg([NSString stringWithFormat:@"kauto: quick tap in %.2fs", d]);
        playMoveAttempt(bestmove, fenSnap, preferredBoard, d);
        return;
    }

    // hung piece / blunder: smart ~2s human "spotted it" reaction, then take
    if (gKBlunderPunish) {
        gKBlunderPunish = NO;
        gKFastDrag = NO;   // the long pause must end with a NORMAL-speed human drag
        dbg([NSString stringWithFormat:@"kauto: punishing hung piece after %.1fs", gKPunishDelay]);
        playMoveAttempt(bestmove, fenSnap, preferredBoard, gKPunishDelay);
        return;
    }

    double delay;
    BOOL fastDrag = NO;
    if (gKAutoClockManaged) {
        // managed mode = search already used the think budget; add only a
        // small human tap delay (80-230ms), never the old 0-5s scatter
        // flag band: only go full 0.1s snap when OUR clock is critical.
        // If only their clock is low we use a quick but reliable tempo so
        // the drag still lands (pure 0.1s + 1-step was failing to register).
        if (gKLastMine >= 0.0 && gKLastMine < kautoFlagThresh(gKPeakMine)) {
            double crit = gKLastMine;
            if (crit <= 4.0) delay = 0.1;
            else delay = 0.1 + ((crit - 4.0) / 6.0) * 0.9;   // 0.1@4s -> 1.0@10s
            fastDrag = YES;
        } else if (gKLastOpp >= 0.0 && gKLastOpp < 8.0 && gKLastMine >= 15.0) {
            // their clock bleeding, we have time: quick but landable
            delay = 0.28 + (arc4random_uniform(1000) / 1000.0) * 0.35;  // 0.28-0.63s
            fastDrag = NO;
        } else {
            // Search already spent the ChessBotX-style allocated think time.
            // Residual human "hand starts moving" + occasional micro-hesitation.
            // Base 0.12-0.48s, plus 12% chance of a longer 0.6-1.4s "wait, is this right?" pause.
            delay = 0.12 + (arc4random_uniform(1000) / 1000.0) * 0.36;
            if (arc4random_uniform(100) < 12) {
                delay += 0.5 + (arc4random_uniform(1000) / 1000.0) * 0.9;  // extra hesitation
            }
        }
    } else {
        // depth fallback: keep a sane pacing curve of our clock
        double mine = -1.0, theirs = -1.0;
        readClocks(preferredBoard, &mine, &theirs);
        if (mine >= 0.0 && mine < kautoFlagThresh(gKPeakMine)) {   // only OUR clock critical
            double crit = mine;
            if (crit <= 4.0) delay = 0.1;
            else delay = 0.1 + ((crit - 4.0) / 6.0) * 0.9;
            fastDrag = YES;
        } else if (theirs >= 0.0 && theirs < 8.0 && mine >= 15.0) {
            delay = 0.15 + (arc4random_uniform(1000) / 1000.0) * 0.2;   // 0.15 - 0.35s
        } else {
            BOOL easy = (gKOurMoveCount < 6);
            BOOL hard = NO;
            delay = kautoFormatDelay(mine, gKPeakMine, easy, hard);
        }
    }
    // No hard 5s cap — ChessBotX-style play-by-time already caps relative to
    // remaining clock and format. Only a final absolute safety for extreme cases.
    if (delay > 180.0) delay = 180.0;

    gKFastDrag = fastDrag;
    dbg([NSString stringWithFormat:@"kauto: %@ in %.2fs (%s%s)",
         bestmove, delay, gKAutoClockManaged ? "engine-managed" : "depth fallback",
         gKFastDrag ? " +fastdrag" : ""]);
    playMoveAttempt(bestmove, fenSnap, preferredBoard, delay);
}

static void applyEngineResult(NSString *bestmove, NSArray *extraMoves, BOOL isMate, int mateIn,
                              double rawEval, UIView *drawBoard) {

    double evalForUs = rawEval;
    if (gMyColor == 1) evalForUs = -rawEval;
    if (isMate && gMyColor == 1) mateIn = -mateIn;

    // ---- Maia Auto: blunder punisher ----
    // compare our eval this turn vs last turn: if it jumped because the
    // opponent gave up material, "spot it" like a human (~2s) and take.
    double prevEvalForSwing = (gKPrevEvalUs > 500.0) ? 0.0 : gKPrevEvalUs;
    gKBlunderPunish = NO;
    if (gKAuto && gMyColor >= 0 && gLastFen.length && fenSideToMove(gLastFen) == gMyColor) {
        double evalSwing = evalForUs - prevEvalForSwing;   // even when we're already winning,
        // a fresh drop is still a hang worth "spotting" - never suppress the trigger
        if ((isMate && mateIn > 0) || evalSwing >= 2.0) {
            // flat ~2s human reaction on any spotted blunder/mate: a real
            // player "sees it, grabs a piece, plays" - longer tails cluster,
            // shorter snaps look mechanical
            gKBlunderPunish = YES;
            // smart ~2s human reaction: fixed 2.0s base with tiny jitter so it
            // never looks mechanical. Under extreme flag pressure (<4s) we still
            // take the piece but shave only a hair so the clock does not bleed.
            gKPunishDelay = 2.0 + ((double)arc4random_uniform(100) / 1000.0 - 0.05);  // 1.95-2.05s
            if ((gKLastMine >= 0.0 && gKLastMine < 4.0) ||
                (gKLastOpp >= 0.0 && gKLastOpp < 4.0))
                gKPunishDelay = 1.7 + ((double)arc4random_uniform(100) / 1000.0);   // 1.7-1.8s only when critically low
            if (isMate && mateIn > 0) dbg(@"kauto: mate spotted - punish in ~2s");
            else dbg([NSString stringWithFormat:@"kauto: eval jumped %+.1f - punish in %.1fs", evalSwing, gKPunishDelay]);
        }
        gKPrevEvalUs = evalForUs;
        // gKPrevTurnFen is maintained by parseFEN: the last observed
        // opponent-to-move position, exactly ONE ply before our turn
    }

    gLastEval = isMate ? (mateIn > 0 ? 999 : -999) : evalForUs;
    gHasEval = YES;

    // eval bar data (white perspective)
    gBarWhiteEval = rawEval;
    gBarIsMate = isMate;
    gBarMateWhite = isMate ? ((gMyColor == 1) ? -mateIn : mateIn) : 0;
    gBarHave = YES;

    NSString *evalStr = @"";
    NSString *btnText = @"♟";
    if (isMate) {
        evalStr = [NSString stringWithFormat:@" M%d", abs(mateIn)];
        btnText = [NSString stringWithFormat:@"M%d", abs(mateIn)];
    } else if (gShowWinPct) {
        double wp = evalToWinPct(evalForUs, NO, 0);
        evalStr = [NSString stringWithFormat:@" %.0f%%", wp];
        btnText = [NSString stringWithFormat:@"%.0f%%", wp];
    } else {
        evalStr = [NSString stringWithFormat:@" %+.1f", evalForUs];
        btnText = [NSString stringWithFormat:@"%+.1f", evalForUs];
    }

    dbg([NSString stringWithFormat:@"suggest: %@%@", bestmove, evalStr]);
    updateFloatBtn(btnText);

    UIView *board = drawBoard;
    if (!board || !board.window) board = gDrawBoard ?: gBoardView;
    if (board) {
        BOOL flipped = detectBoardFlipped(board);
        double arrowEval = isMate ? (mateIn > 0 ? 99 : -99) : evalForUs;
        NSMutableArray *arrows = [NSMutableArray array];
        [arrows addObject:@{@"move": bestmove, @"eval": @(arrowEval), @"rank": @0,
                            @"label": formatEvalLabel(evalForUs, isMate, mateIn)}];
        int rank = 1;
        for (NSDictionary *c in extraMoves) {
            if (rank >= gArrowCount) break;
            [arrows addObject:@{@"move": c[@"move"], @"eval": @(arrowEval), @"rank": @(rank),
                                @"label": c[@"label"] ?: @""}];
            rank++;
        }
        drawArrowsOnBoard(arrows, board, flipped);
        updateEvalBar();
    } else {
        dbg(@"no board ref for arrow");
    }
    gHideArrows = NO;   // new suggestion always shows

    // Maia 79M path: brilliant / big-find extra stare.
    // The main think already happened in managed mode, so only add a modest
    // extra pause (otherwise thinkSec + 6-14s stacks and can flag us).
    if (gKAuto && gKSnapDelay < 0.0 && gKLastMine > 12.0 &&
        ((isMate && mateIn > 0) || (evalForUs - prevEvalForSwing >= 2.0))) {
        double pause;
        if (gKAutoClockManaged) {
            pause = 1.8 + (arc4random_uniform(1000) / 1000.0) * 2.8;  // +1.8-4.6s on top of think
        } else {
            pause = 6.5 + (arc4random_uniform(1000) / 1000.0) * 7.5;  // full stare
        }
        if (pause > gKLastMine * 0.35) pause = MAX(1.5, gKLastMine * 0.35);
        gKSnapDelay = pause;
        dbg([NSString stringWithFormat:@"kauto Maia: brilliant find - staring %.1fs", pause]);
    }

    tryAutoPlay(bestmove, gLastFen, board);
}

static BOOL fenHasBothKings(NSString *fen) {
    NSString *place = [[fen componentsSeparatedByString:@" "] firstObject];
    int K = 0, k = 0;
    for (NSUInteger i = 0; i < place.length; i++) {
        unichar c = [place characterAtIndex:i];
        if (c == 'K') K++; else if (c == 'k') k++;
    }
    return K == 1 && k == 1;
}


// SAN for one UCI move in the given position: board state gives piece/capture,
// Stockfish legal-move enumeration handles disambiguation.
static NSString *sanForMove(NSString *fen, NSString *uci) {
    parseFEN(fen);
    int from = 0, to = 0;
    if (!parseMoveUCI(uci, &from, &to)) return nil;
    if (from < 0 || from > 63 || to < 0 || to > 63) return nil;
    char piece = gBoard[from];
    if (piece == ' ') return nil;
    char up = (char)toupper((unsigned char)piece);

    if (up == 'K' && abs((to % 8) - (from % 8)) == 2)
        return (to % 8 == 6) ? @"O-O" : @"O-O-O";

    BOOL isPawn = (up == 'P');
    BOOL capture = (gBoard[to] != ' ');
    if (!capture && isPawn && to == gEp) capture = YES;

    NSMutableString *san = [NSMutableString string];
    if (!isPawn) [san appendFormat:@"%c", up];
    else if (capture) [san appendFormat:@"%c", 'a' + (from % 8)];

    if (!isPawn && up != 'K') {
        char buf[256 * 6];
        int n = StockfishLegalMoves([fen UTF8String], buf, 256);
        BOOL anyOther = NO, sameFile = NO, sameRank = NO;
        for (int i = 0; i < n; i++) {
            NSString *m = [NSString stringWithFormat:@"%s", buf + i * 6];
            int f2 = 0, t2 = 0;
            if (!parseMoveUCI(m, &f2, &t2)) continue;
            if (f2 == from || t2 != to) continue;
            if (gBoard[f2] != piece) continue;
            anyOther = YES;
            if ((f2 % 8) == (from % 8)) sameFile = YES;
            if ((f2 / 8) == (from / 8)) sameRank = YES;
        }
        if (anyOther) {
            if (!sameFile)      [san appendFormat:@"%c", 'a' + (from % 8)];
            else if (!sameRank) [san appendFormat:@"%c", '1' + (from / 8)];
            else                [san appendFormat:@"%c%c", 'a' + (from % 8), '1' + (from / 8)];
        }
    }

    if (capture) [san appendString:@"x"];
    [san appendFormat:@"%c%c", 'a' + (to % 8), '1' + (to / 8)];
    char promo = (uci.length > 4) ? (char)toupper([uci characterAtIndex:4]) : 0;
    if (promo) [san appendFormat:@"=%c", promo];
    return san;
}

static NSString *buildPGN(void) {
    if (!gUciSeq.length || !gPgnStartFen.length) return nil;

    NSArray *tokens = [gUciSeq componentsSeparatedByString:@" "];
    NSMutableArray *sans = [NSMutableArray array];

    parseFEN(gPgnStartFen);
    NSInteger moveNo = gFull;
    BOOL blackFirst = (gSide == 1);

    for (NSString *tok in tokens) {
        if (tok.length < 4) continue;
        NSString *fen = generateFEN();
        NSString *san = sanForMove(fen, tok);
        if (!san.length) return nil;
        [sans addObject:san];
        int from = 0, to = 0;
        parseMoveUCI(tok, &from, &to);
        char promo = (tok.length > 4) ? (char)tolower([tok characterAtIndex:4]) : 0;
        applyMove(from, to, promo);
    }
    if (!sans.count) return nil;

    NSMutableString *body = [NSMutableString string];
    NSInteger n = moveNo;
    if (!blackFirst) {
        for (NSUInteger i = 0; i < sans.count; i += 2) {
            [body appendFormat:@"%@%@. %@", body.length ? @" " : @"", @(n++), sans[i]];
            if (i + 1 < sans.count) [body appendFormat:@" %@", sans[i + 1]];
        }
    } else {
        [body appendFormat:@"%ld... %@", (long)n, sans[0]];
        for (NSUInteger i = 1; i < sans.count; i += 2) {
            [body appendFormat:@" %ld. %@", ++n, sans[i]];
            if (i + 1 < sans.count) [body appendFormat:@" %@", sans[i + 1]];
        }
    }

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy.MM.dd";

    NSMutableString *pgn = [NSMutableString string];
    [pgn appendFormat:
        @"[Event \"Zephyr\"]\n"
         "[Site \"?\"]\n"
         "[Date \"%@\"]\n"
         "[Round \"?\"]\n"
         "[White \"?\"]\n"
         "[Black \"?\"]\n"
         "[Result \"*\"]\n",
        [df stringFromDate:[NSDate date]]];    NSString *startpos = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
    if (![gPgnStartFen isEqualToString:startpos]) {
        [pgn appendFormat:@"[SetUp \"1\"]\n[FEN \"%@\"]\n", gPgnStartFen];
    }
    [pgn appendFormat:@"\n%@\n*\n", body];
    return pgn;
}

// ---- Catalan-only opening book (white) ----
// The bot plays the Catalan and NOTHING else: each entry is the exact played
// move sequence (UCI, space separated) followed by the book reply. If the
// opponent steps off the Catalan paths there is no entry, so the human model
// handles the position instead of forcing some non-Catalan move.
static const char *kCatalanBook[][2] = {
    {"d2d4 d7d5", "c2c4"},
    {"d2d4 d7d5 c2c4 d5c4", "d1a4"},
    {"d2d4 d7d5 c2c4 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 d7d5 c2c4 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 d7d5 c2c4 e7e6", "g2g3"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 d5c4", "d1a4"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 g8f6", "f1g2"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 g8f6 f1g2 d5c4", "d1a4"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 g8f6 f1g2 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 g8f6 f1g2 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 g8f6 f1g2 f8e7", "g1f3"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 g8f6 f1g2 f8e7 g1f3 d5c4", "d1a4"},
    {"d2d4 d7d5 c2c4 e7e6 g2g3 g8f6 f1g2 f8e7 g1f3 e8g8", "e1g1"},
    {"d2d4 d7d5 c2c4 g8f6", "g2g3"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 d5c4", "d1a4"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 e7e6", "f1g2"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 e7e6 f1g2 d5c4", "d1a4"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 e7e6 f1g2 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 e7e6 f1g2 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 e7e6 f1g2 f8e7", "g1f3"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 e7e6 f1g2 f8e7 g1f3 d5c4", "d1a4"},
    {"d2d4 d7d5 c2c4 g8f6 g2g3 e7e6 f1g2 f8e7 g1f3 e8g8", "e1g1"},
    {"d2d4 e7e6", "c2c4"},
    {"d2d4 e7e6 c2c4 d7d5", "g2g3"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 d5c4", "d1a4"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 g8f6", "f1g2"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 g8f6 f1g2 d5c4", "d1a4"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 g8f6 f1g2 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 g8f6 f1g2 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 g8f6 f1g2 f8e7", "g1f3"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 g8f6 f1g2 f8e7 g1f3 d5c4", "d1a4"},
    {"d2d4 e7e6 c2c4 d7d5 g2g3 g8f6 f1g2 f8e7 g1f3 e8g8", "e1g1"},
    {"d2d4 e7e6 c2c4 g8f6", "g2g3"},
    {"d2d4 e7e6 c2c4 g8f6 g2g3 d7d5", "f1g2"},
    {"d2d4 e7e6 c2c4 g8f6 g2g3 d7d5 f1g2 d5c4", "d1a4"},
    {"d2d4 e7e6 c2c4 g8f6 g2g3 d7d5 f1g2 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 e7e6 c2c4 g8f6 g2g3 d7d5 f1g2 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 e7e6 c2c4 g8f6 g2g3 d7d5 f1g2 f8e7", "g1f3"},
    {"d2d4 e7e6 c2c4 g8f6 g2g3 d7d5 f1g2 f8e7 g1f3 d5c4", "d1a4"},
    {"d2d4 e7e6 c2c4 g8f6 g2g3 d7d5 f1g2 f8e7 g1f3 e8g8", "e1g1"},
    {"d2d4 g8f6", "c2c4"},
    {"d2d4 g8f6 c2c4 d7d5", "g2g3"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 d5c4", "d1a4"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 e7e6", "f1g2"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 e7e6 f1g2 d5c4", "d1a4"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 e7e6 f1g2 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 e7e6 f1g2 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 e7e6 f1g2 f8e7", "g1f3"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 e7e6 f1g2 f8e7 g1f3 d5c4", "d1a4"},
    {"d2d4 g8f6 c2c4 d7d5 g2g3 e7e6 f1g2 f8e7 g1f3 e8g8", "e1g1"},
    {"d2d4 g8f6 c2c4 e7e6", "g2g3"},
    {"d2d4 g8f6 c2c4 e7e6 g2g3 d7d5", "f1g2"},
    {"d2d4 g8f6 c2c4 e7e6 g2g3 d7d5 f1g2 d5c4", "d1a4"},
    {"d2d4 g8f6 c2c4 e7e6 g2g3 d7d5 f1g2 d5c4 d1a4 b8d7", "a4c4"},
    {"d2d4 g8f6 c2c4 e7e6 g2g3 d7d5 f1g2 d5c4 d1a4 c7c6", "a4c4"},
    {"d2d4 g8f6 c2c4 e7e6 g2g3 d7d5 f1g2 f8e7", "g1f3"},
    {"d2d4 g8f6 c2c4 e7e6 g2g3 d7d5 f1g2 f8e7 g1f3 d5c4", "d1a4"},
    {"d2d4 g8f6 c2c4 e7e6 g2g3 d7d5 f1g2 f8e7 g1f3 e8g8", "e1g1"},
};
static const int kCatalanBookN = (int)(sizeof(kCatalanBook) / sizeof(kCatalanBook[0]));

static NSString *catalanBookMove(void) {
    // White Catalan book + basic Black responses so opening actually fires
    if (!gUciSeq) gUciSeq = [NSMutableString string];
    NSString *seq = [gUciSeq stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (gMyColor == 0 || (gMyColor < 0 && seq.length == 0)) {
        // White (or color unknown and we move first)
        if (seq.length == 0) return @"d2d4";
        for (int i = 0; i < kCatalanBookN; i++) {
            NSString *pre = [NSString stringWithUTF8String:kCatalanBook[i][0]];
            if ([seq isEqualToString:pre])
                return [NSString stringWithUTF8String:kCatalanBook[i][1]];
        }
    }
    // Simple Black book so opening isn't completely dead as Black
    if (gMyColor == 1) {
        if ([seq isEqualToString:@"e2e4"]) return @"c7c6";
        if ([seq isEqualToString:@"d2d4"]) return @"d7d5";
        if ([seq isEqualToString:@"d2d4 d7d5 c2c4"]) return @"e7e6";
        if ([seq isEqualToString:@"d2d4 d7d5 c2c4 e7e6 g2g3"]) return @"g8f6";
    }
    return nil;
}

// Fallback repertoire when black leaves the Catalan tree early (...c5, ...g6,
// ...d6, ...b6, ...Nc6 etc.): a clean fianchetto system - g3, Bg2, then b3
// and Bb2 - and after those four moves the human model takes over.
static BOOL fbAt(const char *b, int f, int r, BOOL byWhite, const char *pcs) {
    if (f < 0 || f > 7 || r < 0 || r > 7) return NO;
    char c = b[r * 8 + f];
    if (c == ' ') return NO;
    BOOL white = (c >= 'A' && c <= 'Z');
    if (white != byWhite) return NO;
    return strchr(pcs, c) != NULL;
}

static void fbParse(NSString *fen, char *b) {
    memset(b, ' ', 64);
    NSArray *parts = [fen componentsSeparatedByString:@" "];
    NSString *pl = parts.firstObject ?: @"";
    int sq = 56;
    for (NSUInteger i = 0; i < pl.length; i++) {
        unichar c = [pl characterAtIndex:i];
        if (c == '/') { sq -= 16; }
        else if (c >= '1' && c <= '8') { sq += (c - '0'); }
        else { if (sq >= 0 && sq < 64) b[sq] = (char)c; sq++; }
    }
}

static BOOL fbKingInCheck(NSString *fen, BOOL weWhite) {
    char b[64]; fbParse(fen, b);
    int k = -1;
    for (int i = 0; i < 64; i++) if (b[i] == (weWhite ? 'K' : 'k')) { k = i; break; }
    if (k < 0) return NO;
    int f = k % 8, r = k / 8;
    int pr = r + (weWhite ? 1 : -1);
    if (fbAt(b, f - 1, pr, !weWhite, weWhite ? "p" : "P")) return YES;
    if (fbAt(b, f + 1, pr, !weWhite, weWhite ? "p" : "P")) return YES;
    static const int NN[8][2] = {{1,2},{2,1},{2,-1},{1,-2},{-1,-2},{-2,-1},{-2,1},{-1,2}};
    static const int KK[8][2] = {{1,0},{1,1},{0,1},{-1,1},{-1,0},{-1,-1},{0,-1},{1,-1}};
    for (int i = 0; i < 8; i++) {
        if (fbAt(b, f + NN[i][0], r + NN[i][1], !weWhite, weWhite ? "n" : "N")) return YES;
        if (fbAt(b, f + KK[i][0], r + KK[i][1], !weWhite, weWhite ? "k" : "K")) return YES;
    }
    static const int RR[4][2] = {{1,0},{-1,0},{0,1},{0,-1}};
    static const int BB[4][2] = {{1,1},{1,-1},{-1,1},{-1,-1}};
    for (int i = 0; i < 4; i++) {
        int ff = f + RR[i][0], rr = r + RR[i][1];
        while (ff >= 0 && ff < 8 && rr >= 0 && rr < 8) {
            char c = b[rr * 8 + ff];
            if (c != ' ') {
                if (fbAt(b, ff, rr, !weWhite, weWhite ? "rq" : "RQ")) return YES;
                break;
            }
            ff += RR[i][0]; rr += RR[i][1];
        }
    }
    for (int i = 0; i < 4; i++) {
        int ff = f + BB[i][0], rr = r + BB[i][1];
        while (ff >= 0 && ff < 8 && rr >= 0 && rr < 8) {
            char c = b[rr * 8 + ff];
            if (c != ' ') {
                if (fbAt(b, ff, rr, !weWhite, weWhite ? "bq" : "BQ")) return YES;
                break;
            }
            ff += BB[i][0]; rr += BB[i][1];
        }
    }
    return NO;
}

// pseudo-legality of a quiet plan move: our piece must still be on the from
// square, the to square must not hold our own piece, and a pawn PUSH cannot
// capture (black pieces can take our b-pawn/c1-bishop or sit on b3/g3 - the
// plan move would then never land and the auto would jam on retries)
static BOOL fbPlanLegal(const char *b, NSString *mv) {
    const char *u = [mv UTF8String];
    int from = (u[1] - '1') * 8 + (u[0] - 'a');   // a1=0 .. h8=63 (matches FEN parse)
    int to   = (u[3] - '1') * 8 + (u[2] - 'a');
    char p = b[from];
    if (p == ' ') return NO;                      // our piece is gone (captured/moved)
    if (p >= 'a' && p <= 'z') return NO;          // black piece on from
    char t = b[to];
    if (t >= 'A' && t <= 'Z') return NO;          // our own piece on to
    if (p == 'P' && u[0] == u[2] && t != ' ') return NO;   // pawn push can't capture
    return YES;
}

static NSString *fianchettoFallbackMove(NSString *fen) {
    if (gMyColor == 1) return nil;   // white system only (1 = black)
    if (!gUciSeq || !fen.length) return nil;
    // if we're in check the planned quiet move may not solve it - hand to
    // the model, which always plays a legal answer
    if (fbKingInCheck(fen, YES)) return nil;
    char b[64]; fbParse(fen, b);
    NSString *seq = [NSString stringWithFormat:@" %@ ",
                     [gUciSeq stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]];
    // these from/to squares can only ever be WHITE's moves, so a padded
    // substring search can never match a black move
    NSArray *plan = @[@"g2g3", @"f1g2", @"b2b3", @"c1b2"];
    for (NSString *mv in plan)
        if ([seq rangeOfString:[NSString stringWithFormat:@" %@ ", mv]].location == NSNotFound) {
            if (!fbPlanLegal(b, mv)) return nil;   // plan broken: the model takes over
            return mv;
        }
    return nil;
}

static int humanizedPickIndex(const EngineLine *lines, int count, int elo) {
    if (count < 2 || elo >= 2000) return 0;
    if (!lines[0].hasScore || lines[0].isMate) return 0;

    double T = (2000.0 - (double)elo) / 6.0;
    if (T < 1.0) return 0;
    double maxLoss = 60.0 + (2000.0 - (double)elo) * 0.60;
    if (maxLoss > 900.0) maxLoss = 900.0;

    int n = count > 8 ? 8 : count;
    double w[8]; double sum = 0;
    for (int i = 0; i < n; i++) {
        w[i] = 0;
        if (!lines[i].hasScore || lines[i].isMate) continue;
        double loss = (double)(lines[0].score - lines[i].score);
        if (loss < 0) loss = 0;
        if (loss > maxLoss) continue;
        w[i] = exp(-loss / T);
        sum += w[i];
    }
    if (sum <= 0) return 0;
    double r = ((double)arc4random_uniform(1000000) / 1000000.0) * sum;
    double acc = 0;
    for (int i = 0; i < n; i++) { acc += w[i]; if (w[i] > 0 && r <= acc) return i; }
    return 0;
}

static void fetchMove(NSString *fen);
static void ensureMaiaLoaded(void);
// Maia (human ML model): run the policy pass, shape the think time from the
// model's own confidence (a dominant move = human plays quicker, a close
// call = human thinks longer), then hand the result to the normal flow.
static void maiaSearch(NSString *fen, NSString *snap, BOOL stmWhite,
                       UIView *drawBoard, NSInteger humanElo,
                       double delaySec, BOOL flagMode, EngineResultBlock done) {
    ensureMaiaLoaded();
    // stay inside the model's DESIGNED rating - extrapolating above it makes
    // play stronger but stops looking human (exactly what gets flagged)
    int maiaElo = (int)MAX(800, MIN(2600, gDepth));   // slider sets the human rating directly
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        MaiaGo([fen UTF8String], maiaElo, maiaElo, ^(MaiaResult r) {
            if (!r.ok) { dispatch_async(dispatch_get_main_queue(), ^{ done(nil, 0); }); return; }
            int n = r.count > 0 ? r.count : 1;
            // flag mode: play the strongest CHECKING candidate - relentless
            // checks, exactly how humans flag; never quiet moves
            int src0 = 0;
            if (flagMode) {
                for (int i = 1; i < n; i++)
                    if (r.givesCheck[i]) { src0 = i; break; }
            }
            EngineLine *ls = (EngineLine *)calloc(n, sizeof(EngineLine));
            for (int i = 0; i < n; i++) {
                int src = (i == 0) ? src0 : (i <= src0 ? i - 1 : i);
                strncpy(ls[i].move, r.moves[src], 7); ls[i].move[7] = 0;
                if (i == 0) {
                    // store as side-to-move centipawns so handleEngineLines
                    // (which flips on !stmWhite) yields a true white-perspective eval
                    double we = r.whiteEval;
                    ls[i].hasScore = true;
                    ls[i].score = (int)((stmWhite ? we : -we) * 100.0);
                }
            }
            double top = r.count > 0 ? r.policy[src0] : 1.0;
            double second = 0.0;
            for (int i = 1; i < n; i++) {
                int src = (i <= src0 ? i - 1 : i);
                if (src == src0) continue;
                if (r.policy[src] > second) second = r.policy[src];
            }
            double scale = (top >= 0.65) ? 0.6 : ((top - second) >= 0.25) ? 0.8 : 1.15;
            // flag: no engine think-beat at all - the tap layer owns the 0.1s
            // pacing (a flat beat here stacks on top of the tap delay and the
            // drag gesture, tripling the per-move cost while we're flagging)
            double d = flagMode ? 0.0 : (delaySec * scale);
            int nn = n;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                done(ls, nn);
                free(ls);
            });
        });
    });
}
static NSArray<NSString *> *maiaCandidatePaths(void) {
    NSMutableArray<NSString *> *c = [NSMutableArray array];
    // Prefer 79M if present, fall back to 5m
    NSArray *names = @[@"maia79m.mlpackage", @"maia3_79m.mlpackage", @"maia3_5m.mlpackage"];
    for (NSString *n in names) {
        [c addObject:[NSString stringWithFormat:@"/var/jb/Library/Application Support/Chess/%@", n]];
        [c addObject:[NSString stringWithFormat:@"/Library/Application Support/Chess/%@", n]];
    }
    NSArray *res = [[NSBundle mainBundle] pathsForResourcesOfType:nil inDirectory:nil];
    for (NSString *r in res) {
        for (NSString *n in names) {
            [c addObject:[r stringByAppendingPathComponent:n]];
            [c addObject:[r stringByAppendingPathComponent:[NSString stringWithFormat:@"Chess/%@", n]]];
        }
    }
    NSURL *libDir = [[NSFileManager defaultManager]
                     URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject;
    if (libDir) {
        for (NSString *n in names)
            [c addObject:[[libDir path] stringByAppendingPathComponent:[NSString stringWithFormat:@"Application Support/Chess/%@", n]]];
    }
    return c;
}

static BOOL sMaiaRetryDone = NO;
static void ensureMaiaLoaded(void) {
    if (MaiaAvailable()) return;
    if (sMaiaRetryDone) return;
    sMaiaRetryDone = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        for (NSString *c in maiaCandidatePaths()) {
            if ([[NSFileManager defaultManager] fileExistsAtPath:c]) {
                BOOL ok = MaiaLoad([c UTF8String]);
                dbg([NSString stringWithFormat:@"maia retry load %@: %@", ok ? @"OK" : @"FAIL", c]);
                if (ok) return;
            }
        }
        BOOL ok = MaiaLoadEmbedded();
        dbg([NSString stringWithFormat:@"maia embedded load: %@", ok ? @"OK" : @"FAIL"]);
    });
}

// Shared handler for Zephyr (Stockfish-core) UCI results.
static void handleEngineLines(const EngineLine *lines, int count, int elo,
                              NSString *snap, BOOL stmWhite, UIView *drawBoard) {
    int pick = (count > 0) ? humanizedPickIndex(lines, count, elo) : 0;
    if (pick > 0) dbg([NSString stringWithFormat:@"humanized: played #%d of %d", pick + 1, count]);
    NSString *bm = (count > 0) ? [NSString stringWithUTF8String:lines[pick].move] : nil;
    BOOL hasScore = (count > 0) ? lines[0].hasScore : NO;
    BOOL lmate = (count > 0) ? lines[0].isMate : NO;
    int  lscore = (count > 0) ? lines[0].score : 0;

    int myColor = gMyColor;
    NSMutableArray *extras = [NSMutableArray array];
    for (int i = 0; i < count; i++) {
        if (i == pick) continue;
        NSString *mv = [NSString stringWithUTF8String:lines[i].move];
        double evWhite = 0; BOOL cm = NO; int cMate = 0;
        if (lines[i].hasScore) {
            if (lines[i].isMate) { cm = YES; cMate = stmWhite ? lines[i].score : -lines[i].score; }
            else { double cp = lines[i].score / 100.0; evWhite = stmWhite ? cp : -cp; }
        }
        double evUs = (myColor == 1) ? -evWhite : evWhite;
        int mateUs  = (myColor == 1) ? -cMate : cMate;
        [extras addObject:@{@"move": mv, @"label": formatEvalLabel(evUs, cm, mateUs)}];
    }

    double secondWhite = 0; BOOL have2nd = NO;
    if (count >= 2 && lines[1].hasScore && !lines[1].isMate) {
        double cp = lines[1].score / 100.0;
        secondWhite = stmWhite ? cp : -cp;
        have2nd = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        gFetching = NO;
        if (gPendingFen && ![gPendingFen isEqualToString:gLastFen]) {
            NSString *next = [gPendingFen copy];
            gPendingFen = nil;
            dispatch_async(dispatch_get_main_queue(), ^{ fetchMove(next); });
        } else {
            gPendingFen = nil;
        }
        // a pending FEN means a newer position exists: this result is stale
        // even if snap==gLastFen - never count its move or eval
        if (gPendingFen && ![gPendingFen isEqualToString:snap]) { dbg(@"stale resp (pending)"); return; }
        if (![snap isEqualToString:gLastFen]) { dbg(@"stale resp"); return; }
        double rawWhite = 0; int mateIn = 0; BOOL mate = NO;
        if (bm.length && ![bm isEqualToString:@"(none)"]) {
            if (hasScore) {
                if (lmate) { mate = YES; mateIn = stmWhite ? lscore : -lscore; }
                else { double cp = lscore / 100.0; rawWhite = stmWhite ? cp : -cp; }
            }
            applyEngineResult(bm, extras, mate, mateIn, rawWhite, drawBoard);
        } else {
            // empty result: WITHOUT this the position stays in gLastFen and
            // is never re-fetched - the bot freezes for the rest of the game
            if (gKAuto) {
                gLastFen = nil; gFetching = NO; gPendingFen = nil;
                gLastEngineFEN = nil; gLastEncoded = nil;
            }
        }
        if (gTrackQuality)
            noteUserEval(snap, mate ? 0 : rawWhite, hasScore, lmate,
                         stmWhite ? lscore : -lscore,
                         secondWhite, have2nd, count);
        if (!gKAuto) runDeferredAccuracy();   // kauto: never block the engine queue
    });
}

// ---- HARD-POSITION AWARE staged search (kauto normal tier) ---------------
// A person glances, and if the position is calm plays quickly; if there are
// tactics they PAUSE and calculate. We mimic that: stage 0 searches ~40% of
// the budget, then we read the difficulty from the engine's own lines:
//   - best line clearly better than 2nd (a forcing shot exists)
//   - eval moved a lot since our last search (position flipped)
//   - we are clearly worse (need accuracy)
//   - opponent has a mate
// Hard -> stage 1 burns the rest of the budget. Easy -> plays right away.
// A BIG find (we suddenly win material / we have mate) gets a human
// "double-check" pause before the move lands. Budgets are jittered AFTER
// the cap so move times never cluster (no 10.4/10.5/10.6 giveaways).
static void kautoStageSearch(NSString *fen, NSString *snap, BOOL stmWhite,
                             UIView *drawBoard, NSInteger humanElo,
                             int budget, int stage);

static void kautoStageResult(const EngineLine *lines, int count, NSInteger humanElo,
                             NSString *snap, BOOL stmWhite, UIView *drawBoard,
                             int budget, int stage) {
    if (![snap isEqualToString:gLastFen]) {   // stale: normal flow discards it
        handleEngineLines(lines, count, (int)humanElo, snap, stmWhite, drawBoard);
        return;
    }
    double ev0 = 0, ev1 = 0; BOOL h0 = NO, h1 = NO;
    BOOL weMate = NO, theyMate = NO;
    if (count >= 1 && lines[0].hasScore) {
        h0 = YES;
        double cp = lines[0].score / 100.0;
        ev0 = stmWhite ? cp : -cp;
        if (lines[0].isMate) {
            int mi = stmWhite ? lines[0].score : -lines[0].score;
            weMate = mi > 0; theyMate = mi < 0;
        }
    }
    if (count >= 2 && lines[1].hasScore && !lines[1].isMate) {
        h1 = YES; double cp = lines[1].score / 100.0; ev1 = stmWhite ? cp : -cp;
    }
    double lastEvalUs = (gKPrevEvalUs > 500.0) ? 0.0 : gLastEval;

    BOOL hard = theyMate
             || (h0 && h1 && (ev0 - ev1) >= 0.6)        // one forcing shot (lowered threshold)
             || (h0 && fabs(ev0 - lastEvalUs) >= 1.2)   // position shifted hard
             || (h0 && ev0 <= -1.2)                     // worse - be careful
             || (h0 && h1 && fabs(ev0 - ev1) >= 1.2);   // multi-PV disagreement = calculation needed
    BOOL brilliant = weMate || (h0 && (ev0 - lastEvalUs) >= 2.2);

    if (stage == 0 && hard) {
        dbg(@"kauto: HARD position - pausing and calculating deeper");
        kautoStageSearch(snap, snap, stmWhite, drawBoard, humanElo, budget, 1);
        return;
    }
    if (brilliant) {
        // found something big: a human stares LONG before playing a sac / brilliant -
        // 7-14s pause (bullet included when safe), but never burn more than half the
        // clock and never flag ourselves over it. Extra variance so it doesn't cluster.
        double pause = 7.0 + (arc4random_uniform(1000) / 1000.0) * 7.0;   // 7-14s
        if (gKLastMine >= 0.0 && pause > gKLastMine * 0.45) pause = MAX(2.5, gKLastMine * 0.45);
        // 15% chance of an even longer "is this sound?" stare when we have time
        if (gKLastMine > 20.0 && arc4random_uniform(100) < 15)
            pause = MIN(pause * 1.35, gKLastMine * 0.5);
        gKSnapDelay = pause;
        dbg([NSString stringWithFormat:@"kauto: big find - staring %.1fs before playing", pause]);
    }
    handleEngineLines(lines, count, (int)humanElo, snap, stmWhite, drawBoard);
}

static void kautoStageSearch(NSString *fen, NSString *snap, BOOL stmWhite,
                             UIView *drawBoard, NSInteger humanElo,
                             int budget, int stage) {
    int chunk = (stage == 0) ? (int)(budget * 0.4) : (budget - (int)(budget * 0.4));
    if (chunk < 300) chunk = 300;
    NSInteger searchElo = (NSInteger)MAX(800, MIN(2600, gDepth));   // raw Elo (SF fallback only)
    int multipv = (int)gArrowCount;
    if (humanElo < 1600) multipv = MAX(multipv, 8);
    else if (humanElo < 2000) multipv = MAX(multipv, 4);
    else if (multipv < 2) multipv = 2;
    EngineResultBlock done = ^(const EngineLine *lines, int c) {
        kautoStageResult(lines, c, humanElo, snap, stmWhite, drawBoard, budget, stage);
    };
    dbg([NSString stringWithFormat:@"kauto stage %d: chunk %dms (budget %dms)", stage, chunk, budget]);
    EngineGoMoveTime([fen UTF8String], (int)searchElo, multipv, chunk, done);
}

// Watch the clocks tick up after a move lands — that's the increment.
static void kautoUpdateIncrements(double mine, double opp) {
    if (mine > gKPeakMine) gKPeakMine = mine;   // peak clocks estimate the
    if (opp > gKPeakOpp) gKPeakOpp = opp;       // game's time control (0|10 bullet: ~10s; 1|0: 60s)
    // update each side independently: if one clock label vanishes mid-game
    // the other must keep moving (frozen gKLast* = wrong flag decisions)
    if (mine >= 0.0) {
        if (gKLastMine >= 0.0 && mine > gKLastMine + 0.4 && mine - gKLastMine < 65.0)
            gKIncMine = (int)((mine - gKLastMine) * 1000.0);
        gKLastMine = mine;
    }
    if (opp >= 0.0) {
        if (gKLastOpp >= 0.0 && opp > gKLastOpp + 0.4 && opp - gKLastOpp < 65.0)
            gKIncOpp = (int)((opp - gKLastOpp) * 1000.0);
        gKLastOpp = opp;
    }
}

// flag threshold scales with the time control: 15% of the peak clock,
// clamped to 3s (ultra-bullet 0|10) .. 10s (blitz/rapid). A fixed 10s
// threshold had the bot blitzing from move 1 in 10-second games.
static double kautoFlagThresh(double peak) {
    (void)peak;
    return 10.0;   // under 10 seconds always initiate flag mode
}

// Diff previous opponent-to-move position vs now: true recapture only.
// Requires exactly one of our pieces disappeared and their piece is now on
// that square, and total piece count dropped (filters stale-FEN false positives).
static void kautoAnalyzeOpponentMove(NSString *prev, NSString *now) {
    gKRecaptureSq = -1;
    if (!prev) prev = @"";
    if (!now) now = @"";
    if (!prev.length || !now.length || [prev isEqualToString:now]) return;
    char a[64], b[64];
    fenBoardParse(prev, a);
    fenBoardParse(now, b);
    BOOL weWhite = (gMyColor == 0);
    int oursGone = 0, theirsOnOurSq = 0, captureSq = -1;
    int piecesA = 0, piecesB = 0;
    for (int i = 0; i < 64; i++) {
        if (a[i] && a[i] != ' ') piecesA++;
        if (b[i] && b[i] != ' ') piecesB++;
        char pa = a[i], pb = b[i];
        BOOL paOurs = pa && pa != ' ' && ((weWhite && isupper((unsigned char)pa)) || (!weWhite && islower((unsigned char)pa)));
        BOOL pbTheirs = pb && pb != ' ' && ((weWhite && islower((unsigned char)pb)) || (!weWhite && isupper((unsigned char)pb)));
        if (paOurs && pbTheirs) {
            theirsOnOurSq++;
            captureSq = i;
        }
        if (paOurs && (pb == 0 || pb == ' ')) oursGone++;
    }
    // real capture: one of our pieces is gone, their piece sits on that square,
    // and the board has fewer pieces than before
    if (theirsOnOurSq == 1 && oursGone >= 1 && piecesB < piecesA && captureSq >= 0)
        gKRecaptureSq = captureSq;
}

// Color probe: when a fresh game starts and the color is unknown, watch the
// two clocks - WHITE's clock is the one that starts ticking first. If OUR
// (bottom) clock ticks down, we are white; if theirs does, we are black.
// This replaces the old flow where the color was only learned when the user
// touched a piece.
static double gProbeMine0 = -1, gProbeOpp0 = -1;
static NSDate *gProbeT0 = nil;
static int gProbeFails = 0;
static void kautoProbeColor(UIView *board) {
    if (gMyColor >= 0) { gProbeT0 = nil; return; }
    if (!gOnlineGame) {
        // bot/practice games: no ticking clocks to sample - trust the board
        // orientation RIGHT AWAY, otherwise gMyColor stays unknown forever and
        // the opening book never gets to play move 1
        BOOL flipped = detectBoardFlipped(board);
        setMyColor(flipped ? 1 : 0, @"orientation: bot game (no clock probe)");
        gProbeT0 = nil;
        return;
    }
    double mine = -1.0, opp = -1.0;
    readClocks(board, &mine, &opp);
    if (mine < 0.0 || opp < 0.0) {
        gProbeT0 = nil; gProbeMine0 = -1; gProbeOpp0 = -1;
        // unreadable clocks: still fall back to orientation after a while
        if (++gProbeFails >= 6) {
            gProbeFails = 0;
            BOOL flipped = detectBoardFlipped(board);
            setMyColor(flipped ? 1 : 0, @"flip-fallback: clocks unreadable");
        }
        return;
    }
    if (!gProbeT0 || gProbeMine0 < 0) {
        gProbeMine0 = mine; gProbeOpp0 = opp; gProbeT0 = [NSDate date];
        return;
    }
    if ([[NSDate date] timeIntervalSinceDate:gProbeT0] < 0.8) return;
    double dropMine = gProbeMine0 - mine, dropOpp = gProbeOpp0 - opp;
    gProbeT0 = nil; gProbeMine0 = -1; gProbeOpp0 = -1;
    if (dropMine > 0.5 && dropMine < 30.0) {
        gProbeFails = 0; setMyColor(0, @"clock-probe: our clock ticked -> white"); return;
    }
    if (dropOpp > 0.5 && dropOpp < 30.0) {
        gProbeFails = 0; setMyColor(1, @"clock-probe: their clock ticked -> black"); return;
    }
    // clocks never tick (paused/hidden labels): chess.com shows OUR color at
    // the bottom - flipped board = we are black. After 6 dead windows, trust it.
    if (++gProbeFails >= 6) {
        gProbeFails = 0;
        BOOL flipped = detectBoardFlipped(board);
        setMyColor(flipped ? 1 : 0, @"flip-fallback: board orientation");
    }
}

// Fresh-game detection: standard home ranks + move counters back at move 1.
static BOOL isInitialStartFEN(NSString *fen) {
    if (!fen.length) return NO;
    NSArray *p = [fen componentsSeparatedByString:@" "];
    if (p.count < 6) return NO;
    NSString *pl = p[0];
    BOOL home = ([pl rangeOfString:@"PPPPPPPP"].location != NSNotFound) &&
                ([pl rangeOfString:@"pppppppp"].location != NSNotFound);
    return home && [p[4] isEqualToString:@"0"] && [p[5] isEqualToString:@"1"];
}

// New game reset — fixes Maia Auto bugging out after "start game": the
// previous game's color/fetch-lock/stale-FEN state would make Auto skip the
// first few moves until manual moves re-seeded the detection. Wipe it all so
// the very first move of the new game plays.
static void resetForNewGame(void) {
    // color IS wiped: a new game may have swapped colors, so it must be
    // re-detected. setMyColor() re-arms auto on the change, so move 1
    // premoves the moment the color is known (well under a second).
    gMyColor = -1;
    gLastFen = nil;
    gLastAutoPlayed = nil;
    gPendingFen = nil;
    gFetching = NO;
    gUciSeq = [NSMutableString string];
    gQualFen = nil;
    gAnalyzeWaiting = nil;
    gAccSum = 0; gAccCount = 0;
    gLastMoveQuality = nil;
    for (int i = 0; i < Q_COUNT; i++) gQ[i] = 0;
    for (int p2 = 0; p2 < PH_COUNT; p2++) { gPhaseSum[p2] = 0; gPhaseCnt[p2] = 0; }
    gKIncMine = 0; gKIncOpp = 0; gKLastMine = -1; gKLastOpp = -1;
    gKPeakMine = -1.0; gKPeakOpp = -1.0;
    gKRecaptureSq = -1; gKPrevEvalUs = 999; gKPrevTurnFen = nil; gPrevBoardFEN = nil; gKBlunderPunish = NO; gKSnapDelay = -1.0;
    gKOurMoveCount = 0;
    gLastEncoded = nil;
    gLastEngineFEN = nil;
    gLastFetch = nil;
    dbg(@"new game: state reset (kauto ready)");
}

static void fetchMove(NSString *fen) {
    if (!gEnabled || !fen.length) return;
    if (!fenHasBothKings(fen)) return;
    if (!StockfishFenLegal([fen UTF8String])) { dbg(@"skip illegal pos"); return; }

    // new game: a start position after midgame play = fresh game - wipe
    // state so Auto plays move 1 (works even when gLastFen was nil)
    static BOOL gSawMidgame = NO;
    if (!isInitialStartFEN(fen)) gSawMidgame = YES;
    else if (gSawMidgame) { gSawMidgame = NO; resetForNewGame(); }

    if ([fen isEqualToString:gLastFen]) return;

    // color unknown: probe it from the ticking clocks BEFORE consuming any
    // state - the probe needs repeated samples of the same position
    if (gKAuto && gMyColor < 0) {
        kautoProbeColor(gDrawBoard ?: gBoardView);
        return;
    }

    if (gFetching && gLastFetch && [[NSDate date] timeIntervalSinceDate:gLastFetch] > 45.0) {
        gFetching = NO;
    }
    if (gFetching) { gPendingFen = [fen copy]; return; }

    gLastFen = [fen copy];
    gFetching = YES;
    gLastFetch = [NSDate date];
    NSString *snap = [fen copy];

    __block UIView *drawBoard = gDrawBoard ?: gBoardView;

    BOOL stmWhite = ([fen rangeOfString:@" w "].location != NSNotFound);

    // opening autopilot: premove-speed book moves while still in book

    NSInteger depth = gDepth;
    NSInteger searchElo = (NSInteger)MAX(800, MIN(2600, gDepth));   // raw Elo (SF fallback only)
    NSInteger humanElo = gDepth;    // raw human-model Elo
    dbg([NSString stringWithFormat:@"fetch d%ld: %@", (long)depth,
         [fen substringToIndex:MIN(fen.length, 45)]]);

    // the humanizer needs alternatives: always give the engine at least 2
    // candidates to choose between (8 at weak levels for real variety)
    int multipv = (int)gArrowCount;
    if (humanElo < 1600) multipv = MAX(multipv, 8);
    else if (humanElo < 2000) multipv = MAX(multipv, 4);
    else if (multipv < 2) multipv = 2;

    EngineResultBlock searchDone = ^(const EngineLine *lines, int count) {
        handleEngineLines(lines, count, (int)humanElo, snap, stmWhite, drawBoard);
    };

    // Maia Auto: with a readable clock, let the ENGINE manage its own time
    // (no depth limit, no ms cap — native time management, ChessHv3 style).
    // Works in every format: bullet, blitz, rapid, classic.
    if (gKAuto) {
        if (gMyColor < 0) return;   // probed at fetch entry; never reachable
        gKSnapDelay = -1.0;         // one-shot delays never leak across turns
        double mine = -1.0, opp = -1.0;
        readClocks(drawBoard, &mine, &opp);
        if (mine >= 0.0 && opp >= 0.0) kautoUpdateIncrements(mine, opp);

        // 1. RECAPTURE - needs NO clock: opponent took our piece, take back
        //    instantly (50ms search + 50ms tap = 0.1s)
        kautoAnalyzeOpponentMove(gKPrevTurnFen, fen);
        if (gKRecaptureSq >= 0) {
            int mt = 30;
            gKSnapDelay = 0.12;   // small human snap, not 0.00s
            gKAutoClockManaged = YES;
            dbg([NSString stringWithFormat:@"kauto: true recapture - snap in 0.12s (mt %dms)", mt]);
            if (gUseMaia) {
                ensureMaiaLoaded();
                if (MaiaAvailable()) { maiaSearch(fen, snap, stmWhite, drawBoard, humanElo, 0.0, NO, searchDone); return; }   // recapture: no think beat, the 0.1s tap IS the delay
            }
            EngineGoMoveTime([fen UTF8String], (int)searchElo, multipv, mt, searchDone);
            return;
        }

        // 2. FAST OPENING - needs NO clock: our first 6 moves at 0.1-0.5s
        //    (gKOurMoveCount works for bot games too, where the FEN's
        //    fullmove counter is hardcoded to 1)
        int ourPlies = gKOurMoveCount;
        if (gKBook && gKOurMoveCount < 6) {
            int mt = 250 + (int)arc4random_uniform(350);           // 0.25 - 0.60s think
            gKAutoClockManaged = YES;
            NSString *bookMove = catalanBookMove();
            BOOL startpos = [fen hasPrefix:@"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w"];
            if (startpos && gKOurMoveCount == 0) {
                // fresh game: stale moves from the previous game must never
                // steer move 1; white to move at ply 0 means WE are white
                gUciSeq = [NSMutableString string];
                if (fenSideToMove(fen) == 0) bookMove = @"d2d4";   // Catalan d4, never e4
            }
            // Force Catalan d4 if we are White, move 1, and book returned nothing
            if (!bookMove && (gMyColor == 0 || fenSideToMove(fen) == 0) && gKOurMoveCount == 0)
                bookMove = @"d2d4";
            if (!bookMove && gMyColor == 0 && gKOurMoveCount == 0 && !gUciSeq.length)
                bookMove = @"d2d4";   // move 1 and we are WHITE (never assume from an empty seq: black's first turn can also arrive with no moves played)
            if (!bookMove)
                bookMove = fianchettoFallbackMove(fen);   // black left the Catalan: g3/Bg2/b3/Bb2 system
            if (bookMove) {
                // OPENING BOOK: premove the planned move - nothing else
                dbg([NSString stringWithFormat:@"kauto: OPENING move %d -> %@ (%dms)", gKOurMoveCount + 1, bookMove, mt]);
                static EngineLine sBookLine;
                memset(&sBookLine, 0, sizeof(sBookLine));
                strncpy(sBookLine.move, [bookMove UTF8String], 7); sBookLine.move[7] = 0;
                dispatch_async(dispatch_get_main_queue(), ^{ searchDone(&sBookLine, 1); });
                return;
            }
            dbg([NSString stringWithFormat:@"kauto: opening move %d (off-book) -> human model %dms", gKOurMoveCount, mt]);
            if (gUseMaia) {
                ensureMaiaLoaded();
                if (MaiaAvailable()) { maiaSearch(fen, snap, stmWhite, drawBoard, humanElo, 0.1 + (arc4random_uniform(1000) / 1000.0) * 0.35, NO, searchDone); return; }
            }
            EngineGoMoveTime([fen UTF8String], (int)searchElo, multipv, mt, searchDone);
            return;
        }

        // 3. CLOCK-AWARE tiers - only OUR clock needs to be readable (the
        //    opponent's label can vanish mid-game; flag mode must not die
        //    with it)
        if (mine >= 0.0) {
            gKAutoClockManaged = YES;
            int mt;
            gKTempoBand = NO;
            double threshMine = kautoFlagThresh(gKPeakMine);
            BOOL flagBand = (mine >= 0.0 && mine < threshMine);   // only OUR clock critical
            BOOL tempoBand = (opp >= 0.0 && opp < 12.0 && mine >= 15.0);  // their clock low, we have time
            if (flagBand) {
                // flag band: OUR clock under 10s - scaled 0.1-1.0s (0.1 when <=4s)
                double crit = mine;
                double snap = (crit <= 4.0) ? 0.1 : (0.1 + ((crit - 4.0) / 6.0) * 0.9);
                mt = (int)(snap * 1000);
                gKSnapDelay = snap;
                gKAutoClockManaged = NO;
                gKFastDrag = YES;
                dbg([NSString stringWithFormat:@"kauto FLAG BAND: us %.1fs / them %.1fs - %.2fs (mt %dms)", mine, opp, snap, mt]);
            } else if (opp >= 0.0 && opp < 25.0 && mine >= 15.0) {
                // TEMPO band: their clock is bleeding, we have time
                tempoBand = YES;
                gKTempoBand = YES;
                gKAutoClockManaged = NO;
                gKFastDrag = NO;
                double tempo = 0.28 + (arc4random_uniform(1000) / 1000.0) * 0.40;  // 0.28-0.68s
                gKSnapDelay = tempo;
                mt = (int)(tempo * 1000);
                dbg([NSString stringWithFormat:@"kauto TEMPO: us %.1fs / them %.1fs - %.2fs (mt %dms)", mine, opp, tempo, mt]);
            } else if (mine < 15.0) {
                // rebuild tier: out-tick the opponent, claw the clock back -
                // but in ultra-short games (0|10) there is nothing to rebuild
                // into: tap fast checks instead of a fixed 0.3-0.5s that
                // looked like the bot was stuck at one speed all game
                mt = (gKPeakMine > 25.0)
                   ? 300 + (int)(arc4random_uniform(200))          // 0.3 - 0.5s
                   : 150 + (int)(arc4random_uniform(200));         // 0.15 - 0.35s
                dbg([NSString stringWithFormat:@"kauto REBUILD: %.1fs left (peak %.1f) -> movetime %dms", mine, gKPeakMine, mt]);
            } else {
                // ChessBotX-style play-by-time: allocate remaining clock over
                // an estimated remaining-move forecast. Maia is the human
                // model, so the allocated time becomes the visible think
                // delay (search itself is near-instant).
                int movesLeft = 40;
                if (ourPlies < 8)       movesLeft = 45 - ourPlies;
                else if (ourPlies < 25) movesLeft = 35 - (ourPlies / 2);
                else                    movesLeft = MAX(8, 20 - (ourPlies / 4));
                if (movesLeft < 6) movesLeft = 6;

                double baseSec = (mine > 1.0) ? (mine / (double)movesLeft) : 4.0;
                // wider human variation + occasional longer "calculation" outlier
                double mult = 0.48 + (arc4random_uniform(1000) / 1000.0) * 1.15;  // 0.48-1.63
                if (arc4random_uniform(100) < 9) mult *= 1.35 + (arc4random_uniform(1000)/1000.0)*0.7; // outlier
                double thinkSec = baseSec * mult;
                // format soft ceilings so bullet never sits for 20s
                double softCeil = (gKPeakMine > 0 && gKPeakMine < 20) ? 6.0
                                : (gKPeakMine < 90) ? 18.0
                                : (gKPeakMine < 360) ? 45.0 : 90.0;
                if (thinkSec > softCeil) thinkSec = softCeil;
                if (thinkSec > mine * 0.35) thinkSec = mine * 0.35;
                if (thinkSec < 0.6) thinkSec = 0.6;

                int budget = (int)(thinkSec * 1000.0);
                dbg([NSString stringWithFormat:@"kauto maia play-by-time: ply %d, us %.1fs -> think %.1fs", ourPlies, mine, thinkSec]);
                if (gUseMaia) {
                    ensureMaiaLoaded();
                    if (MaiaAvailable()) {
                        gKSnapDelay = -1.0;
                        gKAutoClockManaged = YES;
                        maiaSearch(fen, snap, stmWhite, drawBoard, humanElo, thinkSec, NO, searchDone);
                        return;
                    }
                }
                kautoStageSearch([fen copy], snap, stmWhite, drawBoard, humanElo, budget, 0);
                return;
            }
            if (gUseMaia) {
                ensureMaiaLoaded();
                if (MaiaAvailable()) { maiaSearch(fen, snap, stmWhite, drawBoard, humanElo, mt / 1000.0, (flagBand || tempoBand), searchDone); return; }
            }
            EngineGoMoveTime([fen UTF8String], (int)searchElo, multipv, mt, searchDone);
            return;
        }

        // 4. clocks unreadable: NEVER fall to the slow depth path - hold pace
        int mt = 900 + (int)arc4random_uniform(701);   // 0.9 - 1.6s, never repeats
        gKAutoClockManaged = YES;
        dbg(@"kauto: clocks unreadable -> 0.9-1.6s");
        if (gUseMaia) {
            ensureMaiaLoaded();
            if (MaiaAvailable()) { maiaSearch(fen, snap, stmWhite, drawBoard, humanElo, mt / 1000.0, NO, searchDone); return; }
        }
        EngineGoMoveTime([fen UTF8String], (int)searchElo, multipv, mt, searchDone);
        return;
    }

    EngineGo([fen UTF8String], (int)depth, (int)searchElo, multipv, searchDone);
}

static __weak id gEngineCtrl = nil;
static __weak id gHookedEngine = nil;

typedef struct { uint64_t w0; uint64_t w1; } RawSwiftString;

typedef RawSwiftString (*SwiftGetFenFunc)(void *self);
static SwiftGetFenFunc gOrigSwiftGetFen = NULL;

typedef NSString *(*SwiftStringBridgeFunc)(uint64_t w0, uint64_t w1);
static SwiftStringBridgeFunc gSwiftStringBridge = NULL;

static NSString *gSwiftFEN = nil;
static BOOL gSwiftHookActive = NO;

static RawSwiftString hook_swiftGetFen(void *self) {
    RawSwiftString result = gOrigSwiftGetFen(self);
    if (gSwiftStringBridge && gEnabled) {
        @autoreleasepool {
            @try {
                NSString *ns = gSwiftStringBridge(result.w0, result.w1);
                if ([ns isKindOfClass:[NSString class]] && ns.length > 10
                    && [ns containsString:@"/"]) {
                    gSwiftFEN = [ns copy];
                }
            } @catch (NSException *e) {}
        }
    }
    return result;
}

typedef RawSwiftString (*SwiftGetTcnFunc)(void *self);
static SwiftGetTcnFunc gOrigSwiftGetTcn = NULL;
static NSString *gSwiftTCN = nil;

static RawSwiftString hook_swiftGetTcn(void *self) {
    RawSwiftString result = gOrigSwiftGetTcn(self);
    if (gSwiftStringBridge && gEnabled) {
        @autoreleasepool {
            @try {
                NSString *ns = gSwiftStringBridge(result.w0, result.w1);
                if ([ns isKindOfClass:[NSString class]] && ns.length > 0) {
                    gSwiftTCN = [ns copy];
                }
            } @catch (NSException *e) {}
        }
    }
    return result;
}

static id searchVCForEngine(UIViewController *vc, int depth) {
    if (!vc || depth > 10) return nil;
    typedef id (*IdGetter)(id, SEL);
    IdGetter getObj = (IdGetter)objc_msgSend;
    SEL fenSel = NSSelectorFromString(@"getCurrentFen");

    NSArray *props = @[@"gameController", @"chessGameController", @"engineController",
                       @"interactor", @"viewModel", @"presenter", @"boardOwner",
                       @"game", @"chessGame", @"activeGame", @"currentGame",
                       @"delegate", @"coordinator"];
    for (NSString *prop in props) {
        SEL sel = NSSelectorFromString(prop);
        if (![vc respondsToSelector:sel]) continue;
        @try {
            id val = getObj(vc, sel);
            if (!val) continue;
            if ([val respondsToSelector:fenSel]) return val;

            for (NSString *sub in props) {
                SEL subSel = NSSelectorFromString(sub);
                if ([val respondsToSelector:subSel]) {
                    @try {
                        id sv = getObj(val, subSel);
                        if (sv && [sv respondsToSelector:fenSel]) return sv;
                    } @catch (NSException *e) {}
                }
            }
        } @catch (NSException *e) {}
    }

    for (UIViewController *child in vc.childViewControllers) {
        id found = searchVCForEngine(child, depth + 1);
        if (found) return found;
    }
    if (vc.presentedViewController) {
        id found = searchVCForEngine(vc.presentedViewController, depth + 1);
        if (found) return found;
    }
    return nil;
}

static UIView *findBoardArea(UIView *view, int depth) {
    if (!view || depth > 25) return nil;
    CGFloat w = view.bounds.size.width, h = view.bounds.size.height;

    if (w > 200 && h > 200 && fabs(w - h) < w * 0.15
        && !view.hidden && view.alpha > 0.1
        && h < [UIScreen mainScreen].bounds.size.height * 0.8) {
        return view;
    }
    for (UIView *sub in view.subviews) {
        UIView *found = findBoardArea(sub, depth + 1);
        if (found) return found;
    }
    return nil;
}

static BOOL processBotBoard(UIView *board);

static id findOnlineGame(UIView *board) {
    if (!board) return nil;
    SEL encSel = NSSelectorFromString(@"encodedMoves");
    NSArray *sels = @[@"game", @"chessGame", @"currentGame", @"gameModel",
                      @"boardModel", @"chessBoardModel", @"viewModel", @"activeGame"];
    UIResponder *r = board;
    for (int d = 0; d < 16 && r; d++) {
        for (NSString *s in sels) {
            SEL sel = NSSelectorFromString(s);
            if ([r respondsToSelector:sel]) {
                @try {
                    id g = ((id (*)(id, SEL))objc_msgSend)(r, sel);
                    if (g && [g respondsToSelector:encSel]) return g;
                } @catch (NSException *e) {}
            }
        }
        r = [r nextResponder];
    }
    return nil;
}

static BOOL drivePuzzle(UIView *board);

static void enginePollTick(void) {
    if (!gEnabled) return;

    if (gHasEval &&
        !(gBotBoard  && isBoardOnScreen(gBotBoard)) &&
        !(gDrawBoard && isBoardOnScreen(gDrawBoard))) {
        clearArrow();
        removeEvalBar();
        updateFloatBtn(@"♟");
        gHasEval = NO;
        gBarHave = NO;
        gLastFen = nil;
        resetAccuracy();
    }

    if (gPuzzleBoard && isBoardOnScreen(gPuzzleBoard)) {
        if (drivePuzzle(gPuzzleBoard)) return;
    }

    BOOL botMoreRecent = gBotSeen && (!gOnlineSeen ||
        [gBotSeen compare:gOnlineSeen] == NSOrderedDescending);

    if (botMoreRecent) {
        if (processBotBoard(gBotBoard)) return;

    }

    if (!gOnlineGame) gOnlineGame = findOnlineGame(gBoardView);
    if (gOnlineGame) {
        if (gOnlineDrawBoard) gDrawBoard = gOnlineDrawBoard;
        reassertArrow(gDrawBoard);
        updateEvalBar();
        @try {
            typedef NSString *(*SG)(id, SEL);
            SEL encSel = NSSelectorFromString(@"encodedMoves");
            if ([gOnlineGame respondsToSelector:encSel]) {
                NSString *encoded = ((SG)objc_msgSend)(gOnlineGame, encSel);
                SEL iSel = NSSelectorFromString(@"initialFEN");
                NSString *iFen = [gOnlineGame respondsToSelector:iSel]
                                  ? ((SG)objc_msgSend)(gOnlineGame, iSel) : nil;
                if (!iFen.length) iFen = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
                NSString *fen = decodeTCNToFEN(iFen, encoded ?: @"");
                if (fen.length) {
                    parseFEN(fen);
                    if (!(gMyColor >= 0 && gMyColor != gSide)) {
                        gForcedFlip = -1;
                        fetchMove(fen);
                    } else {
                        clearArrow();
                        analyzeUserMove(fen);
                    }
                }
            }
        } @catch (NSException *e) {}
        return;
    }

    if (gSwiftHookActive) {
        NSString *sfn = gSwiftFEN;
        if (sfn.length > 10 && [sfn containsString:@"/"]) {
            if (gKAuto && gMyColor < 0) kautoProbeColor(gBoardView ?: gDrawBoard);
            if ([sfn isEqualToString:gLastEngineFEN]) return;
            gLastEngineFEN = [sfn copy];
            parseFEN(sfn);

            if (gMyColor >= 0 && gMyColor != gSide) { analyzeUserMove(sfn); return; }

            dbg([NSString stringWithFormat:@"SWIFT FEN: %@",
                 [sfn substringToIndex:MIN(sfn.length, 55)]]);

            if (!gBoardView || ![(UIView *)gBoardView window]) {
                for (UIWindow *win in [UIApplication sharedApplication].windows) {
                    if (win == gBtnWin || win == gMenuWin) continue;
                    UIView *board = findBoardArea(win, 0);
                    if (board) { gBoardView = board; break; }
                }
            }
            fetchMove(sfn);
            return;
        }

        NSString *tcn = gSwiftTCN;
        if (tcn.length > 0) {
            NSString *startFEN = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
            NSString *decoded = decodeTCNToFEN(startFEN, tcn);
            if (decoded.length > 10 && [decoded containsString:@"/"]) {
                if ([decoded isEqualToString:gLastEngineFEN]) return;
                gLastEngineFEN = [decoded copy];
                parseFEN(decoded);

                if (gMyColor >= 0 && gMyColor != gSide) { analyzeUserMove(decoded); return; }

                dbg([NSString stringWithFormat:@"SWIFT TCN→FEN: %@",
                     [decoded substringToIndex:MIN(decoded.length, 55)]]);

                if (!gBoardView || ![(UIView *)gBoardView window]) {
                    for (UIWindow *win in [UIApplication sharedApplication].windows) {
                        if (win == gBtnWin || win == gMenuWin) continue;
                        UIView *board = findBoardArea(win, 0);
                        if (board) { gBoardView = board; break; }
                    }
                }
                fetchMove(decoded);
                return;
            }
        }

        return;
    }

    if (!gEngineCtrl && gHookedEngine) {
        gEngineCtrl = gHookedEngine;
        dbg([NSString stringWithFormat:@"ENGINE: via hook %@",
             NSStringFromClass([gHookedEngine class])]);
        dumpMoveSelectors(gHookedEngine, @"engine");
    }

    if (!gEngineCtrl) {
        for (UIWindow *win in [UIApplication sharedApplication].windows) {
            UIViewController *root = win.rootViewController;
            if (!root) continue;
            id found = searchVCForEngine(root, 0);
            if (found) {
                gEngineCtrl = found;
                dbg([NSString stringWithFormat:@"ENGINE: found %@",
                     NSStringFromClass([found class])]);
                dumpMoveSelectors(found, @"engine");
                break;
            }
        }
        if (!gEngineCtrl) return;
    }

    NSArray *fenSelNames = @[@"getCurrentFen", @"getMainLineTcnString",
                              @"currentFen", @"fen", @"positionFen"];
    NSString *fen = nil;

    for (NSString *selName in fenSelNames) {
        SEL sel = NSSelectorFromString(selName);

        if ([gEngineCtrl respondsToSelector:sel]) {
            @try {
                typedef NSString *(*StrGetter)(id, SEL);
                NSString *result = ((StrGetter)objc_msgSend)(gEngineCtrl, sel);
                if ([result isKindOfClass:[NSString class]] && result.length > 10
                    && [result containsString:@"/"]) {
                    fen = result;
                    static NSString *sLoggedSel = nil;
                    if (![selName isEqualToString:sLoggedSel]) {
                        sLoggedSel = selName;
                        dbg([NSString stringWithFormat:@"ENGINE FEN via %@", selName]);
                    }
                    break;
                }
            } @catch (NSException *e) {}
        }
    }

    if (!fen) {
        @try {
            typedef NSString *(*StrGetter)(id, SEL);
            SEL fenSel = NSSelectorFromString(@"getCurrentFen");
            NSString *result = ((StrGetter)objc_msgSend)(gEngineCtrl, fenSel);
            if ([result isKindOfClass:[NSString class]] && result.length > 10
                && [result containsString:@"/"]) {
                fen = result;
                static BOOL sLoggedBrute = NO;
                if (!sLoggedBrute) { sLoggedBrute = YES; dbg(@"ENGINE FEN via brute getCurrentFen"); }
            }
        } @catch (NSException *e) {

            static BOOL sLoggedFail = NO;
            if (!sLoggedFail) {
                sLoggedFail = YES;
                dbg([NSString stringWithFormat:@"ENGINE no FEN method works: %@", e.reason]);
            }
            gEngineCtrl = nil;
            return;
        }
    }

    if (!fen) return;
    if (gKAuto && gMyColor < 0) kautoProbeColor(gBoardView ?: gDrawBoard);
    if ([fen isEqualToString:gLastEngineFEN]) return;
    gLastEngineFEN = [fen copy];
    parseFEN(fen);

    if (gMyColor >= 0 && gMyColor != gSide) return;

    dbg([NSString stringWithFormat:@"ENGINE FEN: %@",
         [fen substringToIndex:MIN(fen.length, 55)]]);

    if (!gBoardView || ![(UIView *)gBoardView window]) {
        for (UIWindow *win in [UIApplication sharedApplication].windows) {
            if (win == gBtnWin || win == gMenuWin) continue;
            UIView *board = findBoardArea(win, 0);
            if (board) { gBoardView = board; break; }
        }
    }

    gForcedFlip = -1;
    gDrawBoard = gBoardView;
    fetchMove(fen);
}

typedef void (*OrigLayout)(id, SEL);
static NSMutableDictionary *gOrigLayouts = nil;
static NSDate   *gLastLayoutCheck = nil;   // (gLastEncoded moved to top)

static NSMutableSet *gClassPtrSet = nil;
static void buildClassPtrSet(void) {
    gClassPtrSet = [NSMutableSet set];
    unsigned int n = 0;
    Class *cl = objc_copyClassList(&n);
    for (unsigned int i = 0; i < n; i++)
        [gClassPtrSet addObject:[NSValue valueWithPointer:(__bridge const void *)cl[i]]];
    if (cl) free(cl);
}
static NSString *safeClassName(const void *p) {
    if (!p) return nil;
    if (((uintptr_t)p & 0x7) != 0) return nil;
    if (malloc_size(p) == 0) return nil;
    Class c = object_getClass((__bridge id)p);
    if (!c) return nil;
    if (!gClassPtrSet) buildClassPtrSet();
    if (![gClassPtrSet containsObject:[NSValue valueWithPointer:(__bridge const void *)c]])
        return nil;
    return NSStringFromClass(c);
}

static NSString *gLastBotPlacement = nil;
static int       gBotSide = 0;
static char      gPrevBotBoard[8][8];
static BOOL      gHavePrevBoard = NO;

static NSString *buildBotFEN(UIView *board, int *outUserColor) {
    const uint8_t *base = (const uint8_t *)(__bridge const void *)board;

    Ivar dragIv = class_getInstanceVariable([board class], "pieceDragView");
    if (dragIv) {
        void *dp = *(void *const *)(base + ivar_getOffset(dragIv));
        if (safeClassName(dp) && ((__bridge UIView *)dp).subviews.count > 0) return nil;
    }

    Ivar povIv = class_getInstanceVariable([board class], "piecesOverlayView");
    ptrdiff_t povOff = povIv ? ivar_getOffset(povIv) : 408;
    void *povPtr = *(void *const *)(base + povOff);
    if (!safeClassName(povPtr)) return nil;
    UIView *overlay = (__bridge UIView *)povPtr;

    CGFloat sq = board.bounds.size.width / 8.0;
    if (sq <= 0) return nil;

    const char *LETTERS = "PNBRQK";

    NSArray<UIView *> *snapshot = [overlay.subviews copy];

    uint8_t pcColor[64], pcType[64]; int pcCol[64], pcRow[64], pcN = 0;
    for (UIView *pv in snapshot) {
        if (![NSStringFromClass([pv class]) containsString:@"PieceView"]) continue;

        const void *pvp = (__bridge const void *)pv;
        if (malloc_size(pvp) == 0) continue;
        if (pv.layer.animationKeys.count > 0) return nil;
        if (pv.hidden || pv.alpha < 0.5) return nil;

        const uint8_t *pb = (const uint8_t *)pvp;
        Ivar pieceIv = class_getInstanceVariable([pv class], "piece");
        ptrdiff_t pieceOff = pieceIv ? ivar_getOffset(pieceIv) : 512;
        uint8_t color = *(pb + pieceOff + 0);
        uint8_t type  = *(pb + pieceOff + 16);
        if (color < 1 || color > 2 || type < 1 || type > 6) continue;

        Ivar ghostIv = class_getInstanceVariable([pv class], "isGhost");
        if (ghostIv && *(pb + ivar_getOffset(ghostIv))) return nil;

        CGRect f = [pv convertRect:pv.bounds toView:board];
        CGFloat cx = CGRectGetMidX(f), cy = CGRectGetMidY(f);
        int scol = (int)(cx / sq);
        int srow = (int)(cy / sq);
        if (scol < 0 || scol > 7 || srow < 0 || srow > 7) continue;
        if (fabs(cx - (scol * sq + sq / 2)) > sq * 0.35 ||
            fabs(cy - (srow * sq + sq / 2)) > sq * 0.35) return nil;

        if (pcN < 64) {
            pcColor[pcN] = color; pcType[pcN] = type;
            pcCol[pcN] = scol;    pcRow[pcN] = srow;   pcN++;
        }
    }
    if (pcN < 2) return nil;

    double wSum = 0, bSum = 0; int wN = 0, bN = 0;
    for (int i = 0; i < pcN; i++) {
        if (pcColor[i] == 1) { wSum += pcRow[i]; wN++; }
        else                 { bSum += pcRow[i]; bN++; }
    }
    double wAvg = wN ? wSum / wN : 0.0;
    double bAvg = bN ? bSum / bN : 7.0;
    BOOL flipped = (wAvg < bAvg);
    Ivar flipIv = class_getInstanceVariable([board class], "isFlipped");
    if (flipIv) {
        const uint8_t *bb = (const uint8_t *)(__bridge const void *)board;
        flipped = (*(bb + ivar_getOffset(flipIv)) & 1) ? YES : NO;
    }

    char bd[8][8];
    memset(bd, 0, sizeof(bd));
    for (int i = 0; i < pcN; i++) {
        int rankIdx, file;
        if (!flipped) { rankIdx = 7 - pcRow[i]; file = pcCol[i]; }
        else          { rankIdx = pcRow[i];     file = 7 - pcCol[i]; }
        if (rankIdx < 0 || rankIdx > 7 || file < 0 || file > 7) continue;
        char ch = LETTERS[pcType[i] - 1];
        if (pcColor[i] == 2) ch = (char)(ch + 32);
        bd[rankIdx][file] = ch;
    }

    int wpN = 0, bpN = 0;
    double wpSum = 0, bpSum = 0;
    BOOL illegal = NO;
    for (int r = 0; r < 8; r++) {
        for (int f = 0; f < 8; f++) {
            char ch = bd[r][f];
            if (ch == 'P') { wpSum += r; wpN++; if (r == 0) illegal = YES; }
            else if (ch == 'p') { bpSum += r; bpN++; if (r == 7) illegal = YES; }
        }
    }
    BOOL statInverted = (wpN >= 4 && bpN >= 4 && (wpSum / wpN) - (bpSum / bpN) > 2.0);
    if (illegal || statInverted) {
        char rot[8][8];
        for (int r = 0; r < 8; r++)
            for (int f = 0; f < 8; f++) rot[r][f] = bd[7 - r][7 - f];
        memcpy(bd, rot, sizeof(bd));
        flipped = !flipped;
        static int sLastCorrected = -1;
        if (sLastCorrected != (flipped ? 1 : 0)) {
            sLastCorrected = flipped ? 1 : 0;
            dbg([NSString stringWithFormat:@"orientation corrected -> flipped=%d", flipped]);
        }
    }

    gForcedFlip = flipped ? 1 : 0;

    NSMutableString *pl = [NSMutableString string];
    for (int r = 7; r >= 0; r--) {
        int empty = 0;
        for (int file = 0; file < 8; file++) {
            char ch = bd[r][file];
            if (!ch) { empty++; }
            else {
                if (empty) { [pl appendFormat:@"%d", empty]; empty = 0; }
                [pl appendFormat:@"%c", ch];
            }
        }
        if (empty) [pl appendFormat:@"%d", empty];
        if (r > 0) [pl appendString:@"/"];
    }

    if (gPuzzleCtx) gBotSide = flipped ? 1 : 0;

    NSString *startpos = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR";
    if (![pl isEqualToString:gLastBotPlacement]) {
        if (gPuzzleCtx) {
        } else if ([pl isEqualToString:startpos]) {
            gBotSide = 0;
            if (gAccCount > 0) resetAccuracy();
            [gUciSeq setString:@""];
        } else if (gHavePrevBoard) {

            int whiteMoved = 0, blackMoved = 0;
            for (int r = 0; r < 8; r++) {
                for (int f = 0; f < 8; f++) {
                    char now = bd[r][f];
                    if (now != 0 && now != gPrevBotBoard[r][f]) {
                        if (now >= 'A' && now <= 'Z') whiteMoved++;
                        else                          blackMoved++;
                    }
                }
            }

            if (whiteMoved == 0 && blackMoved == 0) return nil;

            if (whiteMoved > 0 && blackMoved == 0)      gBotSide = 1;
            else if (blackMoved > 0 && whiteMoved == 0) gBotSide = 0;

        } else {
            gBotSide = flipped ? 1 : 0;
        }
        memcpy(gPrevBotBoard, bd, sizeof(bd));
        gHavePrevBoard = YES;
        gLastBotPlacement = [pl copy];
    }

    NSMutableString *cas = [NSMutableString string];
    if (bd[0][4] == 'K' && bd[0][7] == 'R') [cas appendString:@"K"];
    if (bd[0][4] == 'K' && bd[0][0] == 'R') [cas appendString:@"Q"];
    if (bd[7][4] == 'k' && bd[7][7] == 'r') [cas appendString:@"k"];
    if (bd[7][4] == 'k' && bd[7][0] == 'r') [cas appendString:@"q"];
    if (cas.length == 0) [cas setString:@"-"];

    if (outUserColor) *outUserColor = flipped ? 1 : 0;

    return [NSString stringWithFormat:@"%@ %@ %@ - 0 1",
            pl, gBotSide ? @"b" : @"w", cas];
}

static BOOL processBotBoard(UIView *board) {
    if (!board || !board.window) return NO;

    if (![NSStringFromClass([board class]) isEqualToString:@"SwiftChessBoard.ChessBoard"])
        return NO;
    if (!isBoardOnScreen(board)) return NO;
    gBotBoard = board;
    dumpMoveSelectors(board, @"board");

    BOOL inBotGame = NO;
    gPuzzleCtx = NO;
    UIResponder *pr = board;
    for (int pd = 0; pd < 14 && pr; pd++) {
        NSString *cn = NSStringFromClass([pr class]);
        if ([cn containsString:@"Puzzle"] || [cn containsString:@"Tactics"]) {
            inBotGame = YES; gPuzzleCtx = YES; break;
        }
        if ([cn containsString:@"PlayBot"] || [cn containsString:@"Coach"] ||
            [cn containsString:@"Lesson"]) { inBotGame = YES; break; }
        pr = [pr nextResponder];
    }
    if (!inBotGame) return NO;

    gOnlineGame = nil;
    gBoardView = board;
    gDrawBoard = board;
    int userColor = 0;
    NSString *fen = buildBotFEN(board, &userColor);
    if (!fen) return YES;

    setMyColor(userColor, @"processBotBoard");
    static NSString *sLastBotFen = nil;
    if (![fen isEqualToString:sLastBotFen]) {
        sLastBotFen = [fen copy];
        dbg([NSString stringWithFormat:@"BOT FEN: %@", fen]);
    }
    if (gBotSide == userColor) {
        fetchMove(fen);
    } else {
        clearArrow();
        analyzeUserMove(fen);
    }
    return YES;
}

static UIView *resolveDrawBoard(UIView *v) {
    UIView *cur = v;
    for (int i = 0; cur && i < 12; i++) {
        if ([NSStringFromClass([cur class]) isEqualToString:@"SwiftChessBoard.ChessBoard"])
            return cur;
        cur = cur.superview;
    }
    return v;
}

static NSString *buildPuzzleFENFromLabels(UIView *board) {
    if (!board || !board.window) return nil;
    CGRect boardRect = [board convertRect:board.bounds toView:nil];
    if (boardRect.size.width < 40) return nil;

    int flipped = -1;
    @try {
        SEL fs = NSSelectorFromString(@"isFlipped");
        if ([board respondsToSelector:fs]) flipped = ((BOOL (*)(id, SEL))objc_msgSend)(board, fs) ? 1 : 0;
    } @catch (NSException *e) {}

    char bd[8][8];
    memset(bd, 0, sizeof(bd));
    int count = 0;
    double wY = 0, bY = 0;
    int wN = 0, bN = 0;

    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:board.window];
    int visited = 0;
    while (stack.count && visited < 5000) {
        UIView *vw = [stack lastObject];
        [stack removeLastObject];
        visited++;
        for (UIView *sub in vw.subviews) [stack addObject:sub];

        NSString *al = nil;
        @try { al = vw.accessibilityLabel; } @catch (NSException *e) {}
        if (al.length < 7) continue;
        BOOL white;
        if ([al hasPrefix:@"White "]) white = YES;
        else if ([al hasPrefix:@"Black "]) white = NO;
        else continue;

        NSString *rest = [al substringFromIndex:6];
        if (rest.length < 3) continue;
        NSString *sq = [rest substringFromIndex:rest.length - 2];
        NSString *pieceName = [rest substringToIndex:rest.length - 2];
        unichar ff = [sq characterAtIndex:0], rr = [sq characterAtIndex:1];
        if (ff < 'a' || ff > 'h' || rr < '1' || rr > '8') continue;

        CGRect wf = [vw convertRect:vw.bounds toView:nil];
        if (!CGRectContainsPoint(boardRect, CGPointMake(CGRectGetMidX(wf), CGRectGetMidY(wf)))) continue;

        char pc = 0;
        if ([pieceName isEqualToString:@"Pawn"])   pc = 'P';
        else if ([pieceName isEqualToString:@"Knight"]) pc = 'N';
        else if ([pieceName isEqualToString:@"Bishop"]) pc = 'B';
        else if ([pieceName isEqualToString:@"Rook"])   pc = 'R';
        else if ([pieceName isEqualToString:@"Queen"])  pc = 'Q';
        else if ([pieceName isEqualToString:@"King"])   pc = 'K';
        else continue;
        if (!white) pc = (char)tolower(pc);

        int file = ff - 'a', rank = rr - '1';
        bd[rank][file] = pc;
        count++;
        if (white) { wY += CGRectGetMidY(wf); wN++; }
        else       { bY += CGRectGetMidY(wf); bN++; }
    }
    if (count < 2 || count > 32) return nil;

    int wk = 0, bk = 0;
    for (int r = 0; r < 8; r++)
        for (int f = 0; f < 8; f++) {
            if (bd[r][f] == 'K') wk++;
            else if (bd[r][f] == 'k') bk++;
        }
    if (wk != 1 || bk != 1) return nil;

    NSMutableString *pl = [NSMutableString string];
    for (int r = 7; r >= 0; r--) {
        int e = 0;
        for (int f = 0; f < 8; f++) {
            char c = bd[r][f];
            if (!c) { e++; }
            else { if (e) { [pl appendFormat:@"%d", e]; e = 0; } [pl appendFormat:@"%c", c]; }
        }
        if (e) [pl appendFormat:@"%d", e];
        if (r > 0) [pl appendString:@"/"];
    }

    NSMutableString *cas = [NSMutableString string];
    if (bd[0][4] == 'K' && bd[0][7] == 'R') [cas appendString:@"K"];
    if (bd[0][4] == 'K' && bd[0][0] == 'R') [cas appendString:@"Q"];
    if (bd[7][4] == 'k' && bd[7][7] == 'r') [cas appendString:@"k"];
    if (bd[7][4] == 'k' && bd[7][0] == 'r') [cas appendString:@"q"];
    if (!cas.length) [cas setString:@"-"];

    NSString *fenW = [NSString stringWithFormat:@"%@ w %@ - 0 1", pl, cas];
    NSString *fenB = [NSString stringWithFormat:@"%@ b %@ - 0 1", pl, cas];

    if (flipped == 1) return StockfishFenLegal([fenB UTF8String]) ? fenB : nil;
    if (flipped == 0) return StockfishFenLegal([fenW UTF8String]) ? fenW : nil;

    BOOL okW = StockfishFenLegal([fenW UTF8String]);
    BOOL okB = StockfishFenLegal([fenB UTF8String]);
    if (okW && !okB) return fenW;
    if (okB && !okW) return fenB;
    if (!okW && !okB) return nil;
    double wAvg = wN ? wY / wN : 0, bAvg = bN ? bY / bN : 0;
    return (bN && wN && bAvg > wAvg) ? fenB : fenW;
}

static BOOL drivePuzzle(UIView *board) {
    NSString *pf = buildPuzzleFENFromLabels(board);
    if (!pf.length) return NO;
    parseFEN(pf);
    setMyColor(gSide, @"drivePuzzle");
    static NSString *sLastPuzzleFen = nil;
    if (![pf isEqualToString:sLastPuzzleFen]) {
        sLastPuzzleFen = [pf copy];
        dbg([NSString stringWithFormat:@"PUZZLE FEN: %@", pf]);
    }
    gForcedFlip = -1;
    gDrawBoard = board;
    fetchMove(pf);
    return YES;
}

static void hook_layoutSubviews(id self, SEL _cmd) {

    Class c = [self class];
    while (c) {
        NSValue *origVal = gOrigLayouts[NSStringFromClass(c)];
        if (origVal) {
            OrigLayout orig = NULL;
            [origVal getValue:&orig];
            if (orig) orig(self, _cmd);
            break;
        }
        c = class_getSuperclass(c);
    }
    if (!gEnabled) return;

    UIView *boardSelf = (UIView *)self;
    if (!boardSelf.window) return;
    if (CGRectIsEmpty(boardSelf.bounds)) return;

    if (!isBoardOnScreen(boardSelf)) return;

    gBoardView = boardSelf;

    reassertArrow(gDrawBoard);
    updateEvalBar();

    NSDate *now = [NSDate date];
    if (gLastLayoutCheck && [now timeIntervalSinceDate:gLastLayoutCheck] < 0.5) return;
    gLastLayoutCheck = now;

    if (processBotBoard(boardSelf)) gBotSeen = [NSDate date];

    @try {
        typedef id (*IdGetter)(id, SEL);
        IdGetter getObj = (IdGetter)objc_msgSend;
        typedef NSString *(*StrGetter)(id, SEL);
        StrGetter strGet = (StrGetter)objc_msgSend;
        typedef NSInteger (*IntGetter)(id, SEL);
        IntGetter getInt = (IntGetter)objc_msgSend;

        static NSInteger gLastRawColor = -99;
        SEL colorSel = NSSelectorFromString(@"myPieceColor");
        if ([self respondsToSelector:colorSel]) {

            gOnlineDrawBoard = boardSelf;
            NSInteger raw = getInt(self, colorSel);
            if (raw != gLastRawColor) {
                gLastRawColor = raw;
                dbg([NSString stringWithFormat:@"myPieceColor raw=%ld", (long)raw]);
            }

            if (raw == 1) setMyColor(0, [NSString stringWithFormat:@"myPieceColor raw=1 %@", NSStringFromClass([self class])]);
            else if (raw == 2) setMyColor(1, [NSString stringWithFormat:@"myPieceColor raw=2 %@", NSStringFromClass([self class])]);
            else if (raw == 0) {

                SEL flipSel = NSSelectorFromString(@"isFlipped");
                if ([self respondsToSelector:flipSel]) {
                    typedef BOOL (*BoolGetter)(id, SEL);
                    BOOL flipped = ((BoolGetter)objc_msgSend)(self, flipSel);
                    setMyColor(flipped ? 1 : 0, [NSString stringWithFormat:@"raw=0 isFlipped=%d %@", flipped, NSStringFromClass([self class])]);
                }
            }
        } else {

            SEL flipSel2 = NSSelectorFromString(@"isFlipped");
            if ([self respondsToSelector:flipSel2]) {
                typedef BOOL (*BoolGetter)(id, SEL);
                BOOL flipped = ((BoolGetter)objc_msgSend)(self, flipSel2);
                NSInteger newColor = flipped ? 1 : 0;
                if (newColor != gMyColor) {
                    setMyColor(newColor, [NSString stringWithFormat:@"isFlipped-only %@", NSStringFromClass([self class])]);
                    dbg([NSString stringWithFormat:@"color via isFlipped: %@",
                         flipped ? @"black" : @"white"]);
                }
            } else {
                static BOOL gLoggedNoColor = NO;
                if (!gLoggedNoColor) {
                    gLoggedNoColor = YES;
                    dbg(@"WARN: board has no myPieceColor or isFlipped");
                }
            }
        }

        NSArray *gameSelNames = @[@"game", @"chessGame", @"puzzle", @"currentGame",
                                  @"gameModel", @"chessBoardModel", @"boardModel",
                                  @"viewModel", @"botGame", @"playGame", @"activeGame",
                                  @"coachGame", @"lessonGame", @"practiceGame"];
        UIResponder *resp = [(UIView *)self nextResponder];
        id game = nil;
        int chainDepth = 0;
        static NSString *gLoggedChainVC = nil;
        NSMutableString *chainLog = [NSMutableString string];

        while (resp && chainDepth < 20) {
            [chainLog appendFormat:@"%@→", NSStringFromClass([resp class])];
            for (NSString *selName in gameSelNames) {
                SEL sel = NSSelectorFromString(selName);
                if ([resp respondsToSelector:sel]) {
                    @try {
                        id obj = getObj(resp, sel);
                        if (obj) {
                            game = obj;
                            NSString *vcName = NSStringFromClass([resp class]);
                            if (![vcName isEqualToString:gLoggedChainVC]) {
                                gLoggedChainVC = vcName;
                                dbg([NSString stringWithFormat:@"game via .%@ on %@ (class: %@)",
                                     selName, vcName, NSStringFromClass([obj class])]);
                            }
                            break;
                        }
                    } @catch (NSException *e) {}
                }
            }
            if (game) break;
            resp = [resp nextResponder];
            chainDepth++;
        }

        NSString *currentFEN = nil;

        if (game) {
            SEL encSel = NSSelectorFromString(@"encodedMoves");
            if ([game respondsToSelector:encSel]) {
                gOnlineGame = game;
                dumpMoveSelectors(game, @"game");
                gOnlineSeen = [NSDate date];
                gBotBoard = nil;
                NSString *encoded = strGet(game, encSel);
                NSString *encKey = encoded.length ? encoded : @"__EMPTY__";
                if ([encKey isEqualToString:gLastEncoded]) return;
                gLastEncoded = [encKey copy];

                SEL iFenSel = NSSelectorFromString(@"initialFEN");
                NSString *initialFEN = nil;
                if ([game respondsToSelector:iFenSel]) initialFEN = strGet(game, iFenSel);
                if (!initialFEN.length) initialFEN = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
                currentFEN = decodeTCNToFEN(initialFEN, encoded);
            }
        }

        if (!currentFEN && gHookedEngine) {
            SEL hFenSel = NSSelectorFromString(@"getCurrentFen");
            if ([gHookedEngine respondsToSelector:hFenSel]) {
                @try {
                    typedef NSString *(*StrGetter2)(id, SEL);
                    NSString *hfen = ((StrGetter2)objc_msgSend)(gHookedEngine, hFenSel);
                    if (hfen.length > 10 && [hfen containsString:@"/"]) {
                        if ([hfen isEqualToString:gLastEncoded]) return;
                        gLastEncoded = [hfen copy];
                        parseFEN(hfen);
                        currentFEN = hfen;
                        static BOOL gLoggedHk = NO;
                        if (!gLoggedHk) {
                            gLoggedHk = YES;
                            dbg([NSString stringWithFormat:@"FEN via hooked %@",
                                 NSStringFromClass([gHookedEngine class])]);
                        }
                    }
                } @catch (NSException *e) {}
            }
        }

        if (!currentFEN) {

            NSMutableArray *probeTargets = [NSMutableArray array];

            NSArray *linkProps = @[@"delegate", @"dataSource", @"boardOwner", @"owner",
                                    @"coordinator", @"interactor", @"presenter"];
            for (NSString *lp in linkProps) {
                SEL lpSel = NSSelectorFromString(lp);
                if ([self respondsToSelector:lpSel]) {
                    @try {
                        id linked = getObj(self, lpSel);
                        if (linked) [probeTargets addObject:linked];
                    } @catch (NSException *e) {}
                }
            }

            UIResponder *r2 = [(UIView *)self nextResponder];
            int d2 = 0;
            while (r2 && d2 < 15) {
                [probeTargets addObject:r2];
                r2 = [r2 nextResponder];
                d2++;
            }

            SEL fenSel = NSSelectorFromString(@"getCurrentFen");
            NSArray *controllerProps = @[@"gameController", @"chessGameController",
                                         @"engineController", @"interactor", @"boardOwner"];

            for (id target in probeTargets) {

                if ([target respondsToSelector:fenSel]) {
                    @try {
                        NSString *fen = strGet(target, fenSel);
                        if (fen.length > 10 && [fen containsString:@"/"]) {
                            if ([fen isEqualToString:gLastEncoded]) return;
                            gLastEncoded = [fen copy];
                            parseFEN(fen);
                            currentFEN = fen;
                            static BOOL gLoggedEngine = NO;
                            if (!gLoggedEngine) {
                                gLoggedEngine = YES;
                                dbg([NSString stringWithFormat:@"FEN via getCurrentFen on %@",
                                     NSStringFromClass([target class])]);
                            }
                            break;
                        }
                    } @catch (NSException *e) {}
                }

                for (NSString *cp in controllerProps) {
                    SEL cpSel = NSSelectorFromString(cp);
                    if (![target respondsToSelector:cpSel]) continue;
                    @try {
                        id controller = getObj(target, cpSel);
                        if (!controller) continue;

                        if ([controller respondsToSelector:fenSel]) {
                            NSString *fen = strGet(controller, fenSel);
                            if (fen.length > 10 && [fen containsString:@"/"]) {
                                if ([fen isEqualToString:gLastEncoded]) return;
                                gLastEncoded = [fen copy];
                                parseFEN(fen);
                                currentFEN = fen;
                                static BOOL gLoggedCtrl = NO;
                                if (!gLoggedCtrl) {
                                    gLoggedCtrl = YES;
                                    dbg([NSString stringWithFormat:@"FEN via .%@.getCurrentFen on %@",
                                         cp, NSStringFromClass([target class])]);
                                }
                            }
                        }

                        if (!currentFEN) {
                            SEL encSel2 = NSSelectorFromString(@"encodedMoves");
                            if ([controller respondsToSelector:encSel2]) {
                                if (!game) game = controller;
                            }
                        }
                    } @catch (NSException *e) {}
                    if (currentFEN) break;
                }
                if (currentFEN) break;
            }
        }

        if (!currentFEN) {
            NSArray *fenSelNames = @[@"fen", @"currentFEN", @"fenString", @"position",
                                     @"boardFEN", @"fenAfterMove", @"currentPosition",
                                     @"positionFEN", @"boardPosition", @"gameFEN",
                                     @"getCurrentFen"];

            NSMutableArray *targets = [NSMutableArray arrayWithObject:self];
            UIResponder *r3 = [(UIView *)self nextResponder];
            int d3 = 0;
            while (r3 && d3 < 15) {
                [targets addObject:r3];
                r3 = [r3 nextResponder];
                d3++;
            }

            for (id target in targets) {
                for (NSString *selName in fenSelNames) {
                    SEL sel = NSSelectorFromString(selName);
                    if ([target respondsToSelector:sel]) {
                        @try {
                            id result = getObj(target, sel);
                            if ([result isKindOfClass:[NSString class]] && [result length] > 10
                                && [result containsString:@"/"]) {
                                NSString *fen = (NSString *)result;
                                if ([fen isEqualToString:gLastEncoded]) return;
                                gLastEncoded = [fen copy];
                                parseFEN(fen);
                                currentFEN = fen;
                                static NSString *gLoggedFenSrc = nil;
                                NSString *src = [NSString stringWithFormat:@".%@ on %@", selName, NSStringFromClass([target class])];
                                if (![src isEqualToString:gLoggedFenSrc]) {
                                    gLoggedFenSrc = src;
                                    dbg([NSString stringWithFormat:@"FEN via %@", src]);
                                }
                                break;
                            }
                        } @catch (NSException *e) {}
                    }
                }
                if (currentFEN) break;
            }
        }

        if (!game && !currentFEN) {
            static NSString *gLastFailChain = nil;
            static NSDate *gLastFailLog = nil;
            BOOL shouldLog = NO;
            if (![chainLog isEqualToString:gLastFailChain]) shouldLog = YES;
            if (gLastFailLog && [[NSDate date] timeIntervalSinceDate:gLastFailLog] > 10.0) shouldLog = YES;
            if (!gLastFailLog) shouldLog = YES;
            if ([chainLog containsString:@"Puzzle"] && [NSStringFromClass([self class]) hasPrefix:@"CH"]) {
                gPuzzleBoard = (UIView *)self;
                if (drivePuzzle((UIView *)self)) return;
            }
            if (shouldLog && chainLog.length) {
                gLastFailChain = [chainLog copy];
                gLastFailLog = [NSDate date];
                dbg([NSString stringWithFormat:@"no game/FEN in chain: %@", chainLog]);
            }
            return;
        }

        if (!currentFEN) return;

        if (currentFEN.length) {

            if (gMyColor >= 0 && gMyColor != gSide) {

                dispatch_async(dispatch_get_main_queue(), ^{ clearArrow(); });
                return;
            }
            dbg([NSString stringWithFormat:@"FEN: %@", [currentFEN substringToIndex:MIN(currentFEN.length, 55)]]);
            gForcedFlip = -1;

            gDrawBoard = gOnlineDrawBoard ?: resolveDrawBoard(boardSelf);
            fetchMove(currentFEN);
        }
    } @catch (NSException *ex) {
        dbg([NSString stringWithFormat:@"layout err: %@", ex.reason]);
    }
}

typedef void (*OrigSetEncoded)(id, SEL, NSString *);
static OrigSetEncoded gOrigSetEncoded = NULL;

static void hook_setEncodedMoves(id self, SEL _cmd, NSString *encoded) {
    if (gOrigSetEncoded) gOrigSetEncoded(self, _cmd, encoded);
    if (!gEnabled) return;
    if (!encoded) encoded = @"";
    @try {
        gOnlineGame = self;
        gOnlineSeen = [NSDate date];
        dumpMoveSelectors(self, @"game");
        typedef NSString *(*StrGetter)(id, SEL);
        StrGetter strGet = (StrGetter)objc_msgSend;
        SEL iFenSel = NSSelectorFromString(@"initialFEN");
        NSString *initialFEN = nil;
        if ([self respondsToSelector:iFenSel]) initialFEN = strGet(self, iFenSel);
        if (!initialFEN.length) initialFEN = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
        NSString *currentFEN = decodeTCNToFEN(initialFEN, encoded);
        if (currentFEN.length) {
            parseFEN(currentFEN);
            if (gMyColor >= 0 && gMyColor != gSide) return;
            dbg([NSString stringWithFormat:@"FEN(setter): %@", [currentFEN substringToIndex:MIN(currentFEN.length, 55)]]);
            gForcedFlip = -1;
            dispatch_async(dispatch_get_main_queue(), ^{ fetchMove(currentFEN); });
        }
    } @catch (NSException *ex) {
        dbg([NSString stringWithFormat:@"setter err: %@", ex.reason]);
    }
}

@interface CHAppDelegate : NSObject
- (void)applicationDidBecomeActive:(id)app;
@end

%hook CHAppDelegate
- (void)applicationDidBecomeActive:(id)app {
    %orig;
    loadPrefs();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        setupFloatingButton();

        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        if (![d boolForKey:PREF_SHOWN] || ![d boolForKey:PREF_CREDIT2]) {
            [d setBool:YES forKey:PREF_SHOWN];
            [d setBool:YES forKey:PREF_CREDIT2];
            [d synchronize];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                showCredits();
            });
        }
    });
}
%end

static void installBoardHooks(void) {
    NSArray *boardClassNames = @[
        @"CHBoardView",
        @"CHSoloBoardView",
        @"CHSimpleBoardView",
        @"CHDiagramBoardView",
        @"CHAnalysisBoardView"
    ];
    SEL layoutSel = @selector(layoutSubviews);
    for (NSString *name in boardClassNames) {
        if (gOrigLayouts[name]) continue;
        Class cls = objc_getClass(name.UTF8String);
        if (!cls) continue;
        Method m = class_getInstanceMethod(cls, layoutSel);
        if (!m) continue;

        OrigLayout orig = NULL;
        MSHookMessageEx(cls, layoutSel, (IMP)hook_layoutSubviews, (IMP *)&orig);
        if (orig) {
            gOrigLayouts[name] = [NSValue valueWithBytes:&orig objCType:@encode(OrigLayout)];
        }
        dbg([NSString stringWithFormat:@"HOOKED layoutSubviews on %@", name]);
    }

    static BOOL sSwiftBoardHooked = NO;
    if (!sSwiftBoardHooked) {
        unsigned int scCount = 0;
        Class *scClasses = objc_copyClassList(&scCount);
        for (unsigned int i = 0; i < scCount; i++) {
            NSString *scName = NSStringFromClass(scClasses[i]);

            if ([scName containsString:@"SwiftChessBoard"] &&
                ([scName containsString:@"BoardView"] || [scName hasSuffix:@"ChessBoard"])) {
                if (gOrigLayouts[scName]) { sSwiftBoardHooked = YES; continue; }
                Method m = class_getInstanceMethod(scClasses[i], layoutSel);
                if (!m) continue;
                OrigLayout orig = NULL;
                MSHookMessageEx(scClasses[i], layoutSel, (IMP)hook_layoutSubviews, (IMP *)&orig);
                if (orig) {
                    gOrigLayouts[scName] = [NSValue valueWithBytes:&orig objCType:@encode(OrigLayout)];
                }
                dbg([NSString stringWithFormat:@"HOOKED layoutSubviews on %@ (SwiftBoard)", scName]);
                sSwiftBoardHooked = YES;
            }
        }
        free(scClasses);
    }

    static BOOL sSwiftFenHooked = NO;
    if (!sSwiftFenHooked) {

        if (!gSwiftStringBridge) {
            gSwiftStringBridge = (SwiftStringBridgeFunc)dlsym(RTLD_DEFAULT,
                "$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF");
            if (gSwiftStringBridge) {
                dbg(@"Found Swift String bridge");
            } else {
                dbg(@"WARN: Swift String bridge NOT found");
            }
        }

        NSArray *fenSymbols = @[
            @"$s16EngineController19ChessGameControllerC13getCurrentFenSSyF",
            @"$s16EngineController19ChessGameControllerC13getCurrentFenSSyFTo",
            @"$s16EngineController04ChessB0C13getCurrentFenSSyF",
            @"$s16EngineController04ChessbC0C13getCurrentFenSSyF",
        ];
        for (NSString *sym in fenSymbols) {
            void *ptr = dlsym(RTLD_DEFAULT, sym.UTF8String);
            if (ptr) {
                MSHookFunction(ptr, (void *)hook_swiftGetFen, (void **)&gOrigSwiftGetFen);
                gSwiftHookActive = YES;
                sSwiftFenHooked = YES;
                dbg([NSString stringWithFormat:@"HOOKED Swift getCurrentFen: %@", sym]);
                break;
            }
        }

        if (!sSwiftFenHooked) {
            NSArray *tcnSymbols = @[
                @"$s16EngineController19ChessGameControllerC20getMainLineTcnStringSSyF",
                @"$s16EngineController04ChessB0C20getMainLineTcnStringSSyF",
            ];
            for (NSString *sym in tcnSymbols) {
                void *ptr = dlsym(RTLD_DEFAULT, sym.UTF8String);
                if (ptr) {
                    MSHookFunction(ptr, (void *)hook_swiftGetTcn, (void **)&gOrigSwiftGetTcn);
                    gSwiftHookActive = YES;
                    sSwiftFenHooked = YES;
                    dbg([NSString stringWithFormat:@"HOOKED Swift getMainLineTcnString: %@", sym]);
                    break;
                }
            }
        }

        if (!sSwiftFenHooked) {

            NSArray *broadSymbols = @[

                @"$s15ChessPlayBot19ChessGameControllerC13getCurrentFenSSyF",
                @"$s5Chess19ChessGameControllerC13getCurrentFenSSyF",
                @"$s9ChessGame19ChessGameControllerC13getCurrentFenSSyF",

                @"$s16EngineController14GameControllerC13getCurrentFenSSyF",
                @"$s16EngineController0B0C13getCurrentFenSSyF",

                @"$s16EngineController19ChessGameControllerC13getCurrentFenSSyFTj",
                @"$s16EngineController19ChessGameControllerC13getCurrentFenSSyFTq",
            ];
            for (NSString *sym in broadSymbols) {
                void *ptr = dlsym(RTLD_DEFAULT, sym.UTF8String);
                if (ptr) {
                    MSHookFunction(ptr, (void *)hook_swiftGetFen, (void **)&gOrigSwiftGetFen);
                    gSwiftHookActive = YES;
                    sSwiftFenHooked = YES;
                    dbg([NSString stringWithFormat:@"HOOKED Swift FEN (broad): %@", sym]);
                    break;
                }
            }
        }

    }

    static BOOL sEncodedHooked = NO;
    if (!sEncodedHooked) {
        unsigned int count = 0;
        Class *classes = objc_copyClassList(&count);
        SEL target = NSSelectorFromString(@"setEncodedMoves:");
        for (unsigned int i = 0; i < count; i++) {
            if (class_getInstanceMethod(classes[i], target)) {
                NSString *name = NSStringFromClass(classes[i]);
                if ([name hasPrefix:@"UI"] || [name hasPrefix:@"NS"] || [name hasPrefix:@"_"]) continue;
                MSHookMessageEx(classes[i], target, (IMP)hook_setEncodedMoves, (IMP *)&gOrigSetEncoded);
                dbg([NSString stringWithFormat:@"HOOKED setEncodedMoves: on %@", name]);
                sEncodedHooked = YES;
                break;
            }
        }
        free(classes);
    }
}

%ctor {
    gLoadTime = [NSDate date];
    gOrigLayouts = [NSMutableDictionary dictionary];
    loadPrefs();
    dbg(@"loaded v3.1.10 (Maia3-79M, GUI retry, fixed eval, true-recapture only)");
    EngineStart();
    ensureMaiaLoaded();          // pre-warm the human model: no cold-boot lag on move 1

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        installBoardHooks();
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        installBoardHooks();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        installBoardHooks();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        installBoardHooks();
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        setupFloatingButton();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!gFloatBtn || !gBtnWin || gBtnWin.hidden) {
            gBtnWin = nil; gFloatBtn = nil;
            setupFloatingButton();
            dbg(@"GUI: retry setupFloatingButton");
        }
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
            enginePollTick();
        }];
        // instant board recognition: with Maia Auto on the board is scanned
        // every 0.12s at ALL times — new games and opponent moves are seen
        // immediately (eval bar + engine react with no half-second lag)
        [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *t) {
            if (gKAuto) enginePollTick();
        }];
        dbg(@"engine poller started (instant recognition, 0.12s)");
    });
}
