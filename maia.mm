#import "maia.h"
#import "engine.h"
#import <CoreML/CoreML.h>
#import <dlfcn.h>
#import <mach-o/getsect.h>
#import <vector>
#import <string>
#import <unordered_map>
#import <algorithm>
#import <cctype>
#import <cstring>

static MLModel *gMaiaModel = nil;
static std::vector<std::string> gMoves;
static std::unordered_map<std::string, int> gMoveIdx;

static std::string squareName(int sq) {
    char s[3];
    s[0] = 'a' + (sq & 7);
    s[1] = '1' + (sq >> 3);
    s[2] = '\0';
    return std::string(s);
}

static void buildMoveTables(void) {
    if (!gMoves.empty()) return;
    gMoves.resize(4352);
    for (int from = 0; from < 64; from++)
        for (int to = 0; to < 64; to++)
            gMoves[from * 64 + to] = squareName(from) + squareName(to);
    int idx = 4096;
    const char *pieces = "qrbn";
    for (int ff = 0; ff < 8; ff++)
        for (int ft = 0; ft < 8; ft++)
            for (int p = 0; p < 4; p++) {
                char s[6];
                s[0] = 'a' + ff; s[1] = '7';
                s[2] = 'a' + ft; s[3] = '8';
                s[4] = pieces[p]; s[5] = '\0';
                gMoves[idx++] = std::string(s);
            }
    for (int i = 0; i < (int)gMoves.size(); i++)
        gMoveIdx[gMoves[i]] = i;
}

static std::string mirrorUci(const std::string &u) {
    std::string m = u;
    m[1] = '0' + (9 - (u[1] - '0'));
    m[3] = '0' + (9 - (u[3] - '0'));
    return m;
}

static bool parseFenBoard(const char *fen, char board[64], int *sideBlack) {
    for (int i = 0; i < 64; i++) board[i] = 0;
    const char *p = fen;
    int sq = 56;
    while (*p && *p != ' ') {
        char c = *p++;
        if (c == '/') { sq -= 16; }
        else if (c >= '1' && c <= '8') { sq += (c - '0'); }
        else {
            if (sq >= 0 && sq < 64) board[sq] = c;
            sq++;
        }
    }
    while (*p == ' ') p++;
    *sideBlack = (*p == 'b') ? 1 : 0;
    return true;
}


// --- lightweight check detection (flag mode prefers checking moves) ---
static bool onBoard(int f, int r) { return f >= 0 && f < 8 && r >= 0 && r < 8; }

static void applyUciBoard(char b[64], const std::string &uci, bool sideBlack) {
    if (uci.size() < 4) return;
    int ff = uci[0] - 'a', fr = uci[1] - '1', tf = uci[2] - 'a', tr = uci[3] - '1';
    if (ff < 0 || ff > 7 || fr < 0 || fr > 7 || tf < 0 || tf > 7 || tr < 0 || tr > 7) return;
    int from = fr * 8 + ff, to = tr * 8 + tf;
    char pc = b[from];
    if (!pc) return;
    char target = b[to];   // pre-move occupancy (en passant test needs it)
    b[to] = pc;
    b[from] = 0;
    if (uci.size() >= 5) b[to] = sideBlack ? (char)tolower((unsigned char)uci[4])
                                           : (char)toupper((unsigned char)uci[4]);
    if ((pc == 'K' || pc == 'k') && (ff > tf + 1 || tf > ff + 1)) {
        // castling: move the rook too
        if (tf > ff) { b[fr * 8 + 5] = b[fr * 8 + 7]; b[fr * 8 + 7] = 0; }
        else         { b[fr * 8 + 3] = b[fr * 8 + 0]; b[fr * 8 + 0] = 0; }
    }
    if ((pc == 'P' || pc == 'p') && ff != tf && target == 0)
        b[fr * 8 + tf] = 0;   // en passant: diagonal pawn move onto an empty square
}

static bool isSquareAttacked(const char b[64], int sq, bool byBlack) {
    int f = sq % 8, r = sq / 8;
    int pr = byBlack ? r + 1 : r - 1;   // rank a pawn would attack from
    for (int df = -1; df <= 1; df += 2) {
        if (onBoard(f + df, pr)) {
            char c = b[pr * 8 + f + df];
            if (byBlack ? (c == 'p') : (c == 'P')) return true;
        }
    }
    static const int kn[8][2] = {{1,2},{2,1},{2,-1},{1,-2},{-1,-2},{-2,-1},{-2,1},{-1,2}};
    for (int i = 0; i < 8; i++) {
        int nf = f + kn[i][0], nr = r + kn[i][1];
        if (!onBoard(nf, nr)) continue;
        char c = b[nr * 8 + nf];
        if (byBlack ? (c == 'n') : (c == 'N')) return true;
    }
    for (int df = -1; df <= 1; df++)
        for (int dr = -1; dr <= 1; dr++)
            if (df || dr) {
                int nf = f + df, nr = r + dr;
                if (onBoard(nf, nr)) {
                    char c = b[nr * 8 + nf];
                    if (byBlack ? (c == 'k') : (c == 'K')) return true;
                }
            }
    static const int rq[4][2] = {{1,0},{-1,0},{0,1},{0,-1}};
    for (int i = 0; i < 4; i++)
        for (int s = 1; s < 8; s++) {
            int nf = f + rq[i][0] * s, nr = r + rq[i][1] * s;
            if (!onBoard(nf, nr)) break;
            char c = b[nr * 8 + nf];
            if (c) {
                if (byBlack ? (c == 'r' || c == 'q') : (c == 'R' || c == 'Q')) return true;
                break;
            }
        }
    static const int bq[4][2] = {{1,1},{1,-1},{-1,1},{-1,-1}};
    for (int i = 0; i < 4; i++)
        for (int s = 1; s < 8; s++) {
            int nf = f + bq[i][0] * s, nr = r + bq[i][1] * s;
            if (!onBoard(nf, nr)) break;
            char c = b[nr * 8 + nf];
            if (c) {
                if (byBlack ? (c == 'b' || c == 'q') : (c == 'B' || c == 'Q')) return true;
                break;
            }
        }
    return false;
}

static bool moveGivesCheck(const char board[64], const std::string &uci, bool sideBlack) {
    char b[64];
    memcpy(b, board, 64);
    applyUciBoard(b, uci, sideBlack);
    int ks = -1;
    for (int i = 0; i < 64; i++)
        if (b[i] == (sideBlack ? 'K' : 'k')) { ks = i; break; }
    if (ks < 0) return false;
    return isSquareAttacked(b, ks, sideBlack);
}

static int pieceType(char c) {
    switch (c) {
        case 'P': case 'p': return 1;
        case 'N': case 'n': return 2;
        case 'B': case 'b': return 3;
        case 'R': case 'r': return 4;
        case 'Q': case 'q': return 5;
        case 'K': case 'k': return 6;
    }
    return 0;
}

static MLMultiArray *buildTokens(const char *fen, int sideBlack) {
    char board[64];
    int sb = 0;
    parseFenBoard(fen, board, &sb);

    float base[64 * 12];
    for (int i = 0; i < 64 * 12; i++) base[i] = 0.0f;

    for (int sq = 0; sq < 64; sq++) {
        char c = board[sq];
        if (!c) continue;
        int t = pieceType(c);
        if (!t) continue;
        int isBlackPiece = (c >= 'a' && c <= 'z') ? 1 : 0;

        int tsq, tcolorBlack;
        if (sideBlack) {
            tsq = sq ^ 56;
            tcolorBlack = isBlackPiece ? 0 : 1;
        } else {
            tsq = sq;
            tcolorBlack = isBlackPiece;
        }
        int channel = (t - 1) + (tcolorBlack ? 6 : 0);
        base[tsq * 12 + channel] = 1.0f;
    }

    NSError *err = nil;
    MLMultiArray *arr = [[MLMultiArray alloc] initWithShape:@[@1, @64, @96]
                                                   dataType:MLMultiArrayDataTypeFloat32
                                                      error:&err];
    if (!arr) return nil;
    float *dst = (float *)arr.dataPointer;
    for (int sqi = 0; sqi < 64; sqi++)
        for (int f = 0; f < 8; f++)
            for (int ch = 0; ch < 12; ch++)
                dst[sqi * 96 + f * 12 + ch] = base[sqi * 12 + ch];
    return arr;
}

static MLMultiArray *scalarFloat32(int v) {
    NSError *err = nil;
    MLMultiArray *a = [[MLMultiArray alloc] initWithShape:@[@1]
                                                 dataType:MLMultiArrayDataTypeFloat32
                                                    error:&err];
    if (!a) return nil;
    ((float *)a.dataPointer)[0] = (float)v;
    return a;
}

extern "C" bool MaiaLoad(const char *mlpackagePath) {
    if (gMaiaModel) return true;
    buildMoveTables();

    @autoreleasepool {
        NSString *path = [NSString stringWithUTF8String:mlpackagePath];
        NSURL *url = [NSURL fileURLWithPath:path];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return false;

        NSError *err = nil;
        NSURL *compiled = [MLModel compileModelAtURL:url error:&err];
        if (!compiled || err) return false;

        MLModelConfiguration *cfg = [[MLModelConfiguration alloc] init];
        cfg.computeUnits = MLComputeUnitsCPUOnly;
        MLModel *m = [MLModel modelWithContentsOfURL:compiled configuration:cfg error:&err];
        if (!m || err) return false;
        gMaiaModel = m;
    }
    return gMaiaModel != nil;
}

extern "C" bool MaiaAvailable(void) {
    return gMaiaModel != nil;
}

static bool MaiaLoadFromDir(NSString *dir) {
    @autoreleasepool {
        NSError *err = nil;
        NSURL *url = [NSURL fileURLWithPath:dir];
        NSURL *compiled = [MLModel compileModelAtURL:url error:&err];
        if (!compiled || err) return false;

        MLModelConfiguration *cfg = [[MLModelConfiguration alloc] init];
        cfg.computeUnits = MLComputeUnitsCPUOnly;
        MLModel *m = [MLModel modelWithContentsOfURL:compiled configuration:cfg error:&err];
        if (!m || err) return false;
        gMaiaModel = m;
    }
    return gMaiaModel != nil;
}

// Reconstruct the mlpackage from sections embedded in our own dylib and load it
// from the app's temp dir — works even when the app sandbox can't read /var/jb.
extern "C" bool MaiaLoadEmbedded(void) {
    if (gMaiaModel) return true;
    buildMoveTables();

    @autoreleasepool {
        Dl_info info;
        if (!dladdr((void *)&MaiaLoadEmbedded, &info) || !info.dli_fbase) return false;
        const struct mach_header_64 *mh = (const struct mach_header_64 *)info.dli_fbase;

        unsigned long mfLen = 0, mdLen = 0, wLen = 0;
        uint8_t *mf = (uint8_t *)getsectiondata(mh, "__TEXT", "__maia_mfst", &mfLen);
        uint8_t *md = (uint8_t *)getsectiondata(mh, "__TEXT", "__maia_model", &mdLen);
        uint8_t *wg = (uint8_t *)getsectiondata(mh, "__TEXT", "__maia_wghts", &wLen);
        // weights are optional: neuralnetwork models carry them inline in model.mlmodel
        if (!mf || !md || mfLen == 0 || mdLen == 0) return false;

        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"maia79m.mlpackage"];
        [fm removeItemAtPath:dir error:nil];

        NSString *weightsDir = [dir stringByAppendingPathComponent:@"Data/com.apple.CoreML/weights"];
        [fm createDirectoryAtPath:weightsDir withIntermediateDirectories:YES attributes:nil error:nil];

        BOOL ok = [fm createFileAtPath:[dir stringByAppendingPathComponent:@"Manifest.json"]
                              contents:[NSData dataWithBytes:mf length:mfLen] attributes:nil];
        ok = ok && [fm createFileAtPath:[[dir stringByAppendingPathComponent:@"Data/com.apple.CoreML"]
                                         stringByAppendingPathComponent:@"model.mlmodel"]
                               contents:[NSData dataWithBytes:md length:mdLen] attributes:nil];
        if (wg && wLen > 0)
            ok = ok && [fm createFileAtPath:[weightsDir stringByAppendingPathComponent:@"weight.bin"]
                                   contents:[NSData dataWithBytes:wg length:wLen] attributes:nil];
        if (!ok) return false;

        return MaiaLoadFromDir(dir);
    }
}

extern "C" void MaiaGo(const char *fen, int selfElo, int oppoElo, MaiaResultBlock done) {
    MaiaResult res;
    res.move[0] = '\0';
    res.winPct = 0;
    res.whiteEval = 0;
    res.ok = false;

    if (!gMaiaModel) { if (done) done(res); return; }

    std::string fenStr(fen);
    int sideBlack = 0;
    char board[64];
    parseFenBoard(fen, board, &sideBlack);

    char legalBuf[256 * 6];
    int legalCount = StockfishLegalMoves(fen, legalBuf, 256);
    if (legalCount <= 0) { if (done) done(res); return; }

    @autoreleasepool {
        MLMultiArray *tokens = buildTokens(fen, sideBlack);
        MLMultiArray *se = scalarFloat32(selfElo);
        MLMultiArray *oe = scalarFloat32(oppoElo);
        if (!tokens || !se || !oe) { if (done) done(res); return; }

        NSDictionary *feats = @{
            @"tokens": [MLFeatureValue featureValueWithMultiArray:tokens],
            @"self_elo": [MLFeatureValue featureValueWithMultiArray:se],
            @"oppo_elo": [MLFeatureValue featureValueWithMultiArray:oe],
        };
        NSError *err = nil;
        MLDictionaryFeatureProvider *prov =
            [[MLDictionaryFeatureProvider alloc] initWithDictionary:feats error:&err];
        if (!prov || err) { if (done) done(res); return; }

        id<MLFeatureProvider> out = [gMaiaModel predictionFromFeatures:prov error:&err];
        if (!out || err) {
            if (done) done(res);
            return;
        }

        MLMultiArray *moveLogits = [out featureValueForName:@"move_logits"].multiArrayValue;
        MLMultiArray *valueLogits = [out featureValueForName:@"value_logits"].multiArrayValue;
        if (!moveLogits) { if (done) done(res); return; }

        struct Cand { double logit; std::string uci; };
        std::vector<Cand> cands;
        for (int i = 0; i < legalCount; i++) {
            std::string uci(&legalBuf[i * 6]);
            std::string modelUci = sideBlack ? mirrorUci(uci) : uci;
            auto it = gMoveIdx.find(modelUci);
            if (it == gMoveIdx.end()) continue;
            double v = [[moveLogits objectAtIndexedSubscript:it->second] doubleValue];
            cands.push_back({v, uci});
        }
        if (cands.empty()) { if (done) done(res); return; }

        std::sort(cands.begin(), cands.end(),
                  [](const Cand &a, const Cand &b) { return a.logit > b.logit; });

        double mx = cands[0].logit, sum = 0;
        for (auto &c : cands) sum += exp(c.logit - mx);

        int n = (int)cands.size(); if (n > 4) n = 4;
        res.count = n;
        for (int k = 0; k < n; k++) {
            std::strncpy(res.moves[k], cands[k].uci.c_str(), 7);
            res.moves[k][7] = '\0';
            res.policy[k] = exp(cands[k].logit - mx) / sum;
        }
        std::strncpy(res.move, cands[0].uci.c_str(), 7);
        res.move[7] = '\0';
        for (int k = 0; k < n; k++)
            res.givesCheck[k] = moveGivesCheck(board, cands[k].uci, sideBlack != 0);

        double stmScore = 0;
        if (valueLogits && valueLogits.count >= 3) {
            double l[3];
            l[0] = [[valueLogits objectAtIndexedSubscript:0] doubleValue];
            l[1] = [[valueLogits objectAtIndexedSubscript:1] doubleValue];
            l[2] = [[valueLogits objectAtIndexedSubscript:2] doubleValue];
            double mx = fmax(l[0], fmax(l[1], l[2]));
            double e0 = exp(l[0] - mx), e1 = exp(l[1] - mx), e2 = exp(l[2] - mx);
            double s = e0 + e1 + e2;
            double lossP = e0 / s, winP = e2 / s;
            res.winPct = winP * 100.0;
            stmScore = (winP - lossP) * 4.0;
        }
        res.whiteEval = sideBlack ? -stmScore : stmScore;
        res.ok = true;
    }

    if (done) done(res);
}
