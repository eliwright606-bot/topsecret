#import <Foundation/Foundation.h>

typedef struct EngineLine {
    char move[8];
    bool hasScore;
    bool isMate;
    int  score;
} EngineLine;

typedef void (^EngineResultBlock)(const EngineLine *lines, int count);

#ifdef __cplusplus
extern "C" {
#endif

void EngineStart(void);

void EngineGo(const char *fen, int depth, int elo, int multipv, EngineResultBlock done);

// Clock-managed search: no depth limit, no ms cap — the ENGINE's own time
// manager decides how long to think from the real clocks (wtime/btime are
// milliseconds, winc/binc the per-move increments, 0 if unknown). Used by
// Komodo Auto so every format just works and the engine never flags itself.
void EngineGoClock(const char *fen, int elo, int multipv,
                   int wtimeMs, int btimeMs, int wincMs, int bincMs,
                   EngineResultBlock done);

// Hard per-move time budget ("Move to Go" style: clock / MTG). The engine
// must answer within movetimeMs — keeps the pace fast and predictable.
void EngineGoMoveTime(const char *fen, int elo, int multipv,
                      int movetimeMs, EngineResultBlock done);

// Ask the engine to finish its current search NOW and report its best move
// so far (sends the UCI "stop" command). Safe to call anytime.
void EngineStop(void);

int StockfishLegalMoves(const char *fen, char *out, int maxMoves);

bool StockfishFenLegal(const char *fen);

#ifdef __cplusplus
}
#endif
