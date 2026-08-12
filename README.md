# CradleSR Reversal — MT5 reconstruction of signal #1750952

A MetaTrader 5 Expert Advisor rebuilt by reverse-engineering the published
trade history of MQL5 signal
[#1750952](https://www.mql5.com/en/signals/1750952) —
*"Cradle … by SecureFX Trader"*.

The vendor describes it as:

> Custom bots scanning for strong reversal movements on AUDCAD and NZDCAD.
> 4 bots used to pick these movements and trade independent to each other.

That is exactly what this EA implements: four independent bots, each with its
own magic number, symbol list, signal settings and basket, all driven from a
single chart.

**Where the numbers come from:** every default in the EA was measured from the
5,164-row history export. The derivation — with the evidence tables — is in
[`docs/REVERSE_ENGINEERING.md`](docs/REVERSE_ENGINEERING.md), and it is
reproducible from this repo:

```bash
pip install pandas numpy
python3 analysis/analyze_history.py analysis/signal_1750952_history.csv -o analysis/report.txt
```

---

## The strategy in one paragraph

Each bot watches the H1 close of its symbols. When price has run at least
*D* points and closed at the extreme of the last *N* bars, the bot fades it —
buying the low, selling the high — with a fixed take profit and a very wide
5,000-point protective stop. If price keeps running, the bot averages in every
~250 points, up to ten legs, and rewrites the take profit of the whole group
to `breakEven + TP × firstLot / totalLots`, i.e. **the level where the basket
banks exactly the money the first trade was aiming at**. One bot works
differently: at 17:00 server time it brackets the market with a Buy Limit and
a Sell Limit ±350 points away and deletes whatever is left five hours later.

That structure is what produced the observed 73.7 % deal win rate alongside a
95.0 % *basket* win rate.

---

## Install

1. Copy into your terminal's data folder (**File → Open Data Folder**):

   ```
   MQL5/Experts/SecureFX/CradleSR_Reversal.mq5
   MQL5/Include/SecureFX/ReversalBot.mqh
   ```

2. Open `CradleSR_Reversal.mq5` in MetaEditor and press **F7**.
3. Attach it to **one** chart only — any symbol, any period. The bots address
   `AUDCAD` / `NZDCAD` directly, so the chart itself is irrelevant. Make sure
   those symbols exist in Market Watch, and adjust the symbol inputs if your
   broker uses a suffix (`AUDCAD.pro`, `AUDCADm`, …).
4. Enable algorithmic trading.

All distances are given in **5-digit points** (260 points = 26 pips). The EA
converts automatically on 4-digit brokers, so the inputs mean the same thing
either way.

---

## The four bots as shipped

| | Bot 1 "core" | Bot 2 "wide" | Bot 3 "fast" | Bot 4 "straddle" |
|---|---|---|---|---|
| Entry | H1 close, market | H1 close, market | H1 close, market | Buy/Sell Limit pair at 17:00 |
| Symbols | AUDCAD, NZDCAD | AUDCAD | NZDCAD | AUDCAD, NZDCAD |
| Take profit | 260 | 370 | 180 | 300 |
| Stop loss | 5000 | 5000 | 5000 | 3000 |
| Lookback | 12 bars | 12 bars | 6 bars | — |
| Trigger | 150 pts | 200 pts | 120 pts | ±350 pts, 5 h expiry |
| Session | 01–07 server | all day | all day | 17:00 placement |
| Grid step | 250 | 250 | 250 | 600 |
| Lot multiplier | ×1 | ×1 | ×2 | ×2 |
| Max legs | 10 | 10 | 8 | 8 |
| Magic | 17509521 | 17509522 | 17509523 | 17509524 |

Each bot can be switched off on its own (`Bx_Enabled`).

### Notable inputs

| Input | Meaning |
|---|---|
| `Bx_Lookback` / `Bx_MinMove` | The fade trigger: price must move `MinMove` points across `Lookback` H1 bars *and* close at the range extreme. |
| `Bx_TriggerMode` | `SFX_TRIG_POINTS` (fixed) or `SFX_TRIG_ATR` (`Bx_AtrMult` × ATR). The measured straddle widths varied 249–716 points, which hints the original may be volatility-scaled. |
| `Bx_Tolerance` | How far from the exact range extreme the close may sit (default 20 points). |
| `Bx_StartHour` / `Bx_EndHour` | Server-hour window; set both equal to disable. Bot 1 defaults to 01–07 because 73 % of that family's historical entries fell there. |
| `Bx_GridStep` / `Bx_LotMult` / `Bx_MaxLegs` | The averaging grid. **These control the tail risk.** |
| `Bx_LotMode` | `SFX_LOT_FIXED`, or `SFX_LOT_BALANCE` to scale `Bx_BaseLot` per `Bx_BalPerLot` of balance (0.01 per $15,000 reproduces the observed sizing). |
| `InpEquityStopPct` | Account circuit breaker: flatten everything and halt below this % of balance. Off by default; **switch it on before running this live.** |

---

## Honest limits of the reconstruction

This is a reconstruction from a trade list, not a decompilation. Nobody can
recover an exact binary copy from 5,164 rows of executed trades, and this
repository does not claim to be one.

**Pinned down by the data** — the four TP/SL families, the H1 signal timing,
the shared basket stop, the ~250-point grid, the 10-leg cap, the ×1/×2/×3 lot
progressions, the basket-TP formula (65 % of baskets matched within 10
points), the 17:00 straddle geometry (median ±351 points, lifetime 5.0000 h),
and the fact that entries sit at the extreme of the recent range (median
position 0.00 for buys, 1.00 for sells).

**Inferred and worth tuning on your own broker's data** — the exact lookback
and trigger distance, whether the trigger is fixed or ATR-scaled, and whether
Bot 1's Asian-session concentration is a real filter or a by-product of when
AUD/NZD crosses make their extremes. Pinning these needs a tick-level
backtest, which requires price history this reconstruction did not have
access to.

**Not recoverable at all** — anything that left no trace: news filters,
correlation filters between the pairs, and manual intervention (several 2026
closes look manual).

Run it in the Strategy Tester on your own broker's data before anything else,
and expect to re-fit `MinMove` and `Lookback`.

---

## Risk

This is an averaging system with a 5,000-point stop and up to ten legs. That
combination is what produces the very high basket win rate, and it is also
where the risk lives: losses are deferred, and they arrive in one piece. The
source account shows several large balance adjustments (−36,831 in Oct 2022,
−33,388 in May 2022, −12,779 in Mar 2026) whose nature the export does not
explain.

Raising `LotMult` or `MaxLegs` increases the tail far faster than the return.
Use `InpEquityStopPct`, and test on demo first.

---

## Layout

```
MQL5/Experts/SecureFX/CradleSR_Reversal.mq5   the EA: 4 bot instances + inputs
MQL5/Include/SecureFX/ReversalBot.mqh         the engine (one class = one bot)
analysis/analyze_history.py                   reproducible derivation
analysis/signal_1750952_history.csv           the source history export
analysis/report.txt                           generated evidence tables
docs/REVERSE_ENGINEERING.md                   how each number was obtained
```
