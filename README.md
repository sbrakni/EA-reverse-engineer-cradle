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
buying the low, selling the high — with a fixed take profit. If price keeps
running, the bot averages in every *G* points and rewrites the take profit of
the whole group to `breakEven + TP × firstLot / totalLots`, i.e. **the level
where the basket banks exactly the money the first trade was aiming at**. One
bot works differently: at 17:00 server time it brackets the market with a Buy
Limit and a Sell Limit ±350 points away and deletes whatever is left five
hours later. Losses are bounded by money backstops rather than a price stop
(see [Risk controls](#risk-controls)).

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
   `AUDCAD` / `NZDCAD` / `AUDNZD` directly, so the chart itself is irrelevant.
   Make sure those symbols exist in Market Watch, and adjust the symbol inputs
   if your broker uses a suffix (`AUDCAD.pro`, `AUDCADm`, …).
4. Load a preset from `MQL5/Presets/` (see below), or keep the defaults, which
   are the Balanced profile.
5. Enable algorithmic trading.

All distances are given in **5-digit points** (260 points = 26 pips). The EA
converts automatically on 4-digit brokers, so the inputs mean the same thing
either way.

---

## Presets

`MQL5/Presets/` holds four ready-made profiles. Load one in the Strategy
Tester or the EA dialog (**Load** button). Two years of hourly data,
$10,000, 0.01 base lot - full method and caveats in
[`docs/OPTIMISATION.md`](docs/OPTIMISATION.md):

| Profile | CAGR | Max DD | Trades | Basket cap | Portfolio cap | Lots in a full basket |
|---|---|---|---|---|---|---|
| `CradleSR_Original` | 5.0 % | 9.5 % | 627 | 6 % | 12 % | 0.10 |
| `CradleSR_Conservative` | 13.2 % | 3.9 % | 1,861 | 4 % | 8 % | **0.06** |
| `CradleSR_Balanced` *(EA default)* | 17.7 % | 8.0 % | 2,152 | 6 % | 12 % | 0.21 |
| `CradleSR_Aggressive` | 25.7 % | 1.0 % | 3,076 | 8 % | 18 % | **2.55** |

**The last column is the risk, not the drawdown column.** Aggressive shows the
smallest drawdown in the table because its 2x martingale recovered everything
over these two years; a basket that fills completely is 2.55 lots per 0.01 of
base lot, roughly $170k of notional on a $10k account. Conservative earns half
as much and cannot produce that outcome at all.

`Original` reproduces the measured signal parameters, for reference.

## The four bots (Balanced defaults)

| | Bot 1 "core" | Bot 2 "wide" | Bot 3 "fast" | Bot 4 "straddle" |
|---|---|---|---|---|
| Entry | H1 close, market | H1 close, market | H1 close, market | Buy/Sell Limit pair at 17:00 |
| Symbols | AUDCAD, NZDCAD, AUDNZD | NZDCAD | AUDNZD | all three |
| Take profit | 299 | 425 | 207 | 345 |
| Broker stop | none | none | none | none |
| Lookback | 8 bars | 8 bars | 8 bars | - |
| Trigger | 120 pts | 120 pts | 120 pts | +/-350 pts, 5 h expiry |
| Grid step | 200 | 200 | 200 | 200 |
| Lot multiplier | x1.5 | x1.5 | x1.5 | x1.5 |
| Max legs | 6 | 6 | 6 | 6 |
| Magic | 17509521 | 17509522 | 17509523 | 17509524 |

Each bot can be switched off on its own (`Bx_Enabled`).

## Risk controls

The broker-side stop is **off** by default. In the first backtest it fired
once, on 2026-02-11, and cost -608.41 - the entire net profit of nineteen
months - because the grid covers 2,250 points while the stop sat 5,000 points
away, so the full stack rode the last 2,750 points with nothing left to
average with. Removing it doubled the return and removed the worst trade.
The full diagnosis is in [`docs/OPTIMISATION.md`](docs/OPTIMISATION.md).

What bounds the risk instead:

| Input | Meaning |
|---|---|
| `InpMaxBasketLossPct` | Cut **one** basket at this % of balance lost. Keep it above ~4 %: tighter values cut the recoveries this strategy lives on (2 % and 3 % both *lost* money in testing). |
| `InpMaxPortfolioLoss` | Flatten **everything** at this combined % lost. Up to 7 baskets run at once, so this - not the per-basket cap - is what bounds the account. It never fired in two years. |
| `InpMaxSameDirBaskets` | How many bots may hold the same direction on one symbol. `1` prevents the two-bot pile-up that doubled the February loss. |
| `InpMaxBasketLots` | Optional hard ceiling on total basket volume. |
| `InpEquityStopPct` | Last resort: flatten and **halt** the EA. |
| `Bx_StopLoss` | Broker stop in points. `0` = none. Set it only if you also make the grid span it (`GridStep x MaxLegs ~ StopLoss`). |

### Notable inputs

| Input | Meaning |
|---|---|
| `Bx_Lookback` / `Bx_MinMove` | The fade trigger: price must move `MinMove` points across `Lookback` H1 bars *and* close at the range extreme. |
| `Bx_TriggerMode` | `SFX_TRIG_POINTS` (fixed) or `SFX_TRIG_ATR` (`Bx_AtrMult` × ATR). The measured straddle widths varied 249–716 points, which hints the original may be volatility-scaled. |
| `Bx_Tolerance` | How far from the exact range extreme the close may sit (default 40 points; the measured 20 was too strict and cost trades). |
| `Bx_StartHour` / `Bx_EndHour` | Server-hour window; set both equal to disable. The measured signal put 73 % of Bot 1's entries in 01-07, but testing that filter cost more than it saved, so it ships off. |
| `Bx_GridStep` / `Bx_GridFactor` / `Bx_LotMult` / `Bx_MaxLegs` | The averaging grid. **These control the tail risk.** |
| `Bx_LotMode` | `SFX_LOT_FIXED`, or `SFX_LOT_BALANCE` to scale `Bx_BaseLot` per `Bx_BalPerLot` of balance (0.01 per $15,000 reproduces the observed sizing). |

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

Raising `LotMult` or `MaxLegs` increases the tail far faster than the return:
going from the Conservative profile to Aggressive roughly doubles the return
and multiplies a full basket's size by 42×. Size the account against the
portfolio cap (8–18 % depending on profile), not against the backtest
drawdown, and test on demo first.

---

## Layout

```
MQL5/Experts/SecureFX/CradleSR_Reversal.mq5   the EA: 4 bot instances + inputs
MQL5/Include/SecureFX/ReversalBot.mqh         the engine (one class = one bot)
MQL5/Presets/*.set                            four risk profiles
analysis/analyze_history.py                   derives the strategy from the signal history
analysis/signal_1750952_history.csv           the source history export
analysis/report.txt                           generated evidence tables
analysis/_engine.py                           Python replica of the EA
analysis/evaluate_presets.py                  scores the presets on 2y of hourly data
analysis/make_presets.py                      generates the .set files from the EA inputs
docs/REVERSE_ENGINEERING.md                   how each number was obtained
docs/OPTIMISATION.md                          the stop-loss diagnosis and the parameter work
```
