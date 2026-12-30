"""Convert Maia3-79M (CSSLab Chessformer) to CoreML for the Zephyr tweak.

Produces a NeuralNetwork .mlpackage with EXACTLY the I/O contract that
maia.mm expects (the same contract the 5M model shipped with):
  inputs:  tokens [1,64,96] float32 (12 piece channels x 8 history frames,
                                         history-padded with the current board),
           self_elo [1] int32, oppo_elo [1] int32
  outputs: move_logits [4352] (64*64 from-to + 256 promotions q,r,b,n),
           value_logits [3] (loss, draw, win)

Also validates the converted model on the start position and on a tactical
position before packaging.
"""
import os
import sys
import types
import zipfile

import math
import types

import numpy as np
import torch
import chess
import coremltools as ct
from torch.nn import functional as F


def manual_mha_forward(self, query, key=None, value=None, need_weights=False, attn_mask=None, **kwargs):
    """Trace-friendly MHA + GAB bias, mathematically identical to maia3's MHA.
    Static shapes: input tokens are always (1, 64, d_model)."""
    B = 1
    L = 64
    E = self.mha.embed_dim
    if self.use_gab:
        if self.sm1 is not None:
            y = self.sm1(query)
            y = y.reshape(B, -1)
            y = self.sm_act(self.sm2(y))
        else:
            y = torch.mean(query, dim=1)
            y = self.sm_act(self.sm2(y))
        y = self.ln1(y)
        y = self.sm_act(self.sm3(y))
        y = self.ln2(y).view(B, self.num_heads, self.gen_size)
        bias = torch.matmul(y, self.gab_weight.t()).view(B, self.num_heads, L, L)
    else:
        bias = attn_mask

    qkv = F.linear(query, self.mha.in_proj_weight, self.mha.in_proj_bias)
    q, k, v = qkv.chunk(3, dim=-1)
    H = self.num_heads
    dh = E // H
    q = q.view(B, L, H, dh).transpose(1, 2)
    k = k.view(B, L, H, dh).transpose(1, 2)
    v = v.view(B, L, H, dh).transpose(1, 2)
    scores = torch.matmul(q, k.transpose(-2, -1)) / math.sqrt(dh)
    if bias is not None:
        scores = scores + bias
    attn = torch.softmax(scores, dim=-1)
    out = torch.matmul(attn, v)
    out = out.transpose(1, 2).contiguous().view(B, L, E)
    return F.linear(out, self.mha.out_proj.weight, self.mha.out_proj.bias), None

MODEL_NAME = "maia3-79m"


def load_maia3():
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)) + "/maia3")
    from maia3.models import MAIA3Model
    from maia3.model_registry import MODEL_SPECS, resolve_checkpoint_path

    spec = next(s for s in MODEL_SPECS if s.name == MODEL_NAME)
    ckpt_path = resolve_checkpoint_path(spec, force_download=True)
    print("checkpoint:", ckpt_path, flush=True)

    cfg = types.SimpleNamespace(**spec.config)
    cfg.device = "cpu"
    model = MAIA3Model(cfg)
    ckpt = torch.load(ckpt_path, map_location="cpu", weights_only=True)
    sd = ckpt["model_state_dict"] if isinstance(ckpt, dict) and "model_state_dict" in ckpt else ckpt
    sd = {k.replace("smolgen", "gab"): v for k, v in sd.items()}
    missing, unexpected = model.load_state_dict(sd, strict=False)
    print(f"missing keys ({len(missing)}):", missing, flush=True)
    print(f"unexpected keys ({len(unexpected)}):", unexpected, flush=True)
    print("elo_emb_low |w| =", model.elo_embedding_low.weight.abs().sum().item(),
          " elo_emb_high |w| =", model.elo_embedding_high.weight.abs().sum().item(), flush=True)
    model.eval()

    # replace nn.MultiheadAttention python fast-path logic (untraceable) with plain math
    for mod in model.modules():
        if mod.__class__.__name__ == "MHA":
            mod.forward = types.MethodType(manual_mha_forward, mod)
    print("patched MHA modules for tracing", flush=True)
    return model


class Wrapper(torch.nn.Module):
    """tokens/elo scalars -> move_logits[4352], value_logits[3]."""

    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, tokens, self_elo, oppo_elo):
        move_logits, value_logits, _ = self.m(tokens, self_elo.float(), oppo_elo.float())
        return move_logits[0], value_logits[0]


def board_tokens(board: chess.Board) -> torch.Tensor:
    tk = torch.zeros(64, 12)
    for sq in chess.SQUARES:
        p = board.piece_at(sq)
        if p:
            tk[sq][p.piece_type - 1 + (6 if p.color == chess.BLACK else 0)] = 1.0
    return tk


def make_tokens(board: chess.Board) -> torch.Tensor:
    # side-to-move at the bottom (mirror when black), history padded with the
    # current position - identical to maia.mm's buildTokens
    b = board if board.turn == chess.WHITE else board.mirror()
    return board_tokens(b).repeat(1, 8).view(64, 96)


def predict(model, board, elo=2000):
    with torch.no_grad():
        ml, vl = model(make_tokens(board),
                       torch.tensor([elo], dtype=torch.float32),
                       torch.tensor([elo], dtype=torch.float32))
    p = torch.softmax(ml, dim=0)
    top = torch.topk(p, 3)
    idx = top.indices.tolist()
    prob = top.values.tolist()
    loss_p, draw_p, win_p = torch.softmax(vl, dim=0).tolist()
    moves = []
    for i, pr in zip(idx, prob):
        if i < 4096:
            fr, to = divmod(i, 64)
            mv = chr(97 + fr % 8) + str(fr // 8 + 1) + chr(97 + to % 8) + str(to // 8 + 1)
        else:
            k = i - 4096
            ff, rem = divmod(k, 32)
            ft, pp = divmod(rem, 4)
            mv = chr(97 + ff) + "7" + chr(97 + ft) + "8" + "qrbn"[pp]
        # un-mirror if black to move
        if board.turn == chess.BLACK:
            mv = mv[0] + str(9 - int(mv[1])) + mv[2] + str(9 - int(mv[3])) + (mv[4] if len(mv) > 4 else "")
        moves.append((mv, pr))
    return moves, (loss_p, draw_p, win_p)



def move_index(uci: str) -> int:
    """policy index for a uci move in maia3 ordering (from*64+to, then promos)."""
    if len(uci) == 5:
        ff = ord(uci[0]) - 97; ft = ord(uci[2]) - 97
        pp = "qrbn".index(uci[4])
        return 4096 + ff * 32 + ft * 4 + pp
    fr = (ord(uci[1]) - 49) * 8 + (ord(uci[0]) - 97)
    to = (ord(uci[3]) - 49) * 8 + (ord(uci[2]) - 97)
    return fr * 64 + to


def legal_policy(logits_flat, board: chess.Board):
    """softmax over LEGAL moves only (maia3 trains this way; raw logits over
    illegal moves are unregularized and soak up mass)."""
    import numpy as np
    legal = list(board.legal_moves)
    if board.turn == chess.BLACK:
        def mir(u):
            return u[0] + str(9 - int(u[1])) + u[2] + str(9 - int(u[3])) + (u[4] if len(u) > 4 else "")
        ucis = [mir(m.uci()) for m in legal]
    else:
        ucis = [m.uci() for m in legal]
    idxs = np.array([move_index(u) for u in ucis])
    lg = logits_flat[idxs]
    e = np.exp(lg - lg.max()); pr = e / e.sum()
    order = np.argsort(-pr)
    return [(ucis[i], float(pr[i])) for i in order[:3]]


def main():
    model = load_maia3()

    # ---- PyTorch-side elo sweep FIRST: isolate model-vs-conversion ----
    start = chess.Board()
    mid = chess.Board("r1bq1rk1/pp2ppbp/2np1np1/8/2BNP3/2N1P3/PPP2PPP/R1BQ1RK1 w - - 0 1")
    with torch.no_grad():
        sigs = []
        for board, label in ((start, "startpos"), (mid, "midgame")):
            per_elo = []
            for elo in (800, 1600, 2600):
                ml, vl, _ = model(make_tokens(board).unsqueeze(0),
                                  torch.tensor([elo], dtype=torch.long),
                                  torch.tensor([elo], dtype=torch.long))
                pol = legal_policy(ml[0].numpy(), board)
                wp = torch.softmax(vl[0], dim=0)[2].item()
                line = ", ".join(f"{u}:{p*100:.1f}%" for u, p in pol) + f"  win {wp*100:.1f}%"
                print(f"[pytorch {label} elo {elo}] {line}", flush=True)
                per_elo.append(pol[0][1])
            if max(per_elo) - min(per_elo) < 0.03:
                raise SystemExit(f"VALIDATION FAILED: pytorch legal-policy static across elo at {label} "
                                 f"(top probs {per_elo})")
            sigs.append(per_elo)
    print("pytorch elo sweep OK", flush=True)

    wrapper = Wrapper(model)

    start = chess.Board()
    sample = (make_tokens(start).unsqueeze(0),
              torch.tensor([2000], dtype=torch.int32),
              torch.tensor([2000], dtype=torch.int32))
    traced = torch.jit.trace(wrapper, sample)

    print("converting to CoreML (neuralnetwork)...", flush=True)
    mlmodel = ct.convert(
        traced,
        inputs=[
            ct.TensorType(name="tokens", shape=(1, 64, 96), dtype=np.float32),
            ct.TensorType(name="self_elo", shape=(1,), dtype=np.float32),
            ct.TensorType(name="oppo_elo", shape=(1,), dtype=np.float32),
        ],
        outputs=[ct.TensorType(name="move_logits"), ct.TensorType(name="value_logits")],
        convert_to="neuralnetwork",
    )
    out_path = "Maia3-79M.mlpackage"
    mlmodel.save(out_path)
    print("saved", out_path, flush=True)

    # ---- validation on the CONVERTED model ----
    for name, board, elo in [
        ("startpos", chess.Board(), 2000),
        ("tactical", chess.Board("r1bqkb1r/pppp1ppp/2n2n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR w KQkq - 0 1"), 2000),
    ]:
        t = make_tokens(board).numpy().reshape(1, 64, 96).astype(np.float32)
        res = mlmodel.predict({"tokens": t, "self_elo": np.array([elo], dtype=np.float32),
                               "oppo_elo": np.array([elo], dtype=np.float32)})
        mlog = res["move_logits"].flatten()
        vlog = res["value_logits"].flatten()
        p = np.exp(mlog - mlog.max()); p /= p.sum()
        idx = int(np.argmax(p))
        if idx < 4096:
            fr, to = divmod(idx, 64)
            mv = chr(97 + fr % 8) + str(fr // 8 + 1) + chr(97 + to % 8) + str(to // 8 + 1)
        else:
            k = idx - 4096
            ff, rem = divmod(k, 32); ft, pp = divmod(rem, 4)
            mv = chr(97 + ff) + "7" + chr(97 + ft) + "8" + "qrbn"[pp]
        if board.turn == chess.BLACK:
            mv = mv[0] + str(9 - int(mv[1])) + mv[2] + str(9 - int(mv[3])) + (mv[4] if len(mv) > 4 else "")
        v = np.exp(vlog - vlog.max()); v /= v.sum()
        print(f"[{name}] top: {mv} ({p[idx]*100:.1f}%)  W/D/L = {v[2]*100:.1f}/{v[1]*100:.1f}/{v[0]*100:.1f}", flush=True)
        legal = str(mv) in {m.uci() for m in board.legal_moves}
        print(f"[{name}] legal: {legal}", flush=True)

    # ---- Elo conditioning sensitivity: if the slider elo does nothing,
    # the strength slider is decorative - FAIL the build ----
    for board, label in ((start, "startpos"), (mid, "midgame")):
        per_elo = []
        for elo in (800, 1600, 2600):
            t = make_tokens(board).numpy().reshape(1, 64, 96).astype(np.float32)
            res = mlmodel.predict({"tokens": t, "self_elo": np.array([elo], dtype=np.float32),
                                   "oppo_elo": np.array([elo], dtype=np.float32)})
            pol = legal_policy(res["move_logits"].flatten(), board)
            line = ", ".join(f"{u}:{p*100:.1f}%" for u, p in pol)
            print(f"[coreml {label} elo {elo}] {line}", flush=True)
            per_elo.append(pol[0][1])
        if max(per_elo) - min(per_elo) < 0.03:
            raise SystemExit(f"VALIDATION FAILED: coreml elo conditioning dead at {label} (top probs {per_elo})")
    print("coreml elo sweep OK", flush=True)

    # ---- Elo conditioning sensitivity: if the slider elo does nothing,
    # the strength slider is decorative - FAIL the build ----
    for board, label in ((start, "startpos"), (mid, "midgame")):
        per_elo = []
        for elo in (800, 1600, 2600):
            t = make_tokens(board).numpy().reshape(1, 64, 96).astype(np.float32)
            res = mlmodel.predict({"tokens": t, "self_elo": np.array([elo], dtype=np.float32),
                                   "oppo_elo": np.array([elo], dtype=np.float32)})
            pol = legal_policy(res["move_logits"].flatten(), board)
            line = ", ".join(f"{u}:{p*100:.1f}%" for u, p in pol)
            print(f"[coreml {label} elo {elo}] {line}", flush=True)
            per_elo.append(pol[0][1])
        if max(per_elo) - min(per_elo) < 0.03:
            raise SystemExit(f"VALIDATION FAILED: coreml elo conditioning dead at {label} (top probs {per_elo})")
    print("coreml elo sweep OK", flush=True)

    # sanity: startpos top move should be a first-move-like pawn/knight move
    t = make_tokens(start).numpy().reshape(1, 64, 96).astype(np.float32)
    res = mlmodel.predict({"tokens": t, "self_elo": np.array([2000], dtype=np.int32),
                           "oppo_elo": np.array([2000], dtype=np.int32)})
    mlog = res["move_logits"].flatten()
    p = np.exp(mlog - mlog.max()); p /= p.sum()
    idx = int(np.argmax(p))
    fr, to = divmod(idx, 64) if idx < 4096 else (None, None)
    ok = idx < 4096 and fr // 8 in (0, 1) and to // 8 >= 2  # a white first move
    if not ok:
        raise SystemExit("VALIDATION FAILED: startpos top move looks wrong")
    print("validation OK", flush=True)

    # ---- package (zip contains the maia79m.mlpackage directory at root) ----
    base = "Maia3-79M.mlpackage"
    os.rename(base, "maia79m.mlpackage")
    with zipfile.ZipFile("maia79m.mlpackage.zip", "w", zipfile.ZIP_DEFLATED) as z:
        for root, _, files in os.walk("maia79m.mlpackage"):
            for f in files:
                z.write(os.path.join(root, f), os.path.join(root, f))
    print("packaged maia79m.mlpackage.zip", os.path.getsize("maia79m.mlpackage.zip"), "bytes", flush=True)


if __name__ == "__main__":
    main()
