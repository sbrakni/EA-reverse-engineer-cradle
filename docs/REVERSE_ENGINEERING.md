# Reverse engineering of MQL5 signal #1750952

> *"Custom bots scanning for strong reversal movements on AUDCAD and NZDCAD.
> 4 bots used to pick these movements and trade independent to each other."*
> — vendor description of the signal

Everything below is derived from a single input: the signal's published trade
history (`analysis/signal_1750952_history.csv`, 5,164 rows). No source code,
no vendor material and no broker data were available. Re-run the derivation
with:

```bash
python3 analysis/analyze_history.py analysis/signal_1750952_history.csv -o analysis/report.txt
```

`analysis/report.txt` in this repository is the output of that command and is
the source of every number quoted here.

---

## 1. What the account actually did

| | |
|---|---|
| Positions | 5,036 |
| Pending orders (unfilled) | 115 |
| Balance operations | 13 |
| Period | 2022-05-17 → 2026-08-11 |
| Net profit | 25,089.56 |
| Deal win rate | 73.7 % |
| **Basket win rate** | **95.0 %** |
| Mean basket result | +8.27 |
| Worst basket | −269.82 |

Symbols traded: **AUDCAD** (2,044), **NZDCAD** (1,878), **AUDNZD** (1,114).
AUDNZD stops on 2025-04-03; the two pairs named in the vendor description are
the ones still running.

The gap between the 73.7 % deal win rate and the 95.0 % *basket* win rate is
the first structural clue: individual losing trades are routinely carried and
closed as part of a profitable group, not cut. This is an averaging/recovery
system, not a stop-and-reverse one.

---

## 2. Baskets, not trades

Positions on the same symbol are closed **at the same second and at the same
price** in groups. Grouping by (symbol, close time) yields 3,033 baskets:

| Legs | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 |
|---|---|---|---|---|---|---|---|---|---|---|
| Baskets | 1954 | 609 | 255 | 102 | 56 | 22 | 18 | 5 | 7 | 5 |

Ten legs is the hard ceiling in four years of history — the grid is capped.

---

## 3. Entry timing: the signal is evaluated on H1

A "first leg" is a position opened while no other position of the same symbol
and direction was already open (1,460 of 5,036). Of the bar-aligned ones, the
minute-of-hour distribution is decisive:

| Minute mark | Count |
|---|---|
| :00 | 635 |
| :15 / :30 / :45 (avg) | 16.7 |
| other 5-minute marks (avg) | 10.4 |

If the bots ran on M5 or M15 the other marks would be populated at a similar
rate. They are not. **Entries are decided on the H1 close.** The many
odd-second entries are grid additions and pending-order fills, not signals.

Weekday distribution is flat (Mon 306 … Fri 288) — no day filter. Server-hour
distribution is *not* flat, and differs per bot (see §6).

---

## 4. The pending orders give the mechanism away

115 pending orders survive in the export, all of them unfilled ones:

* 58 Buy Limit, 56 Sell Limit, 1 Buy Stop
* **114 of 115 placed at 17:00 server time**
* lifetime: median **exactly 5.0000 h**, min 0.04 h, max 5.41 h
* stop loss: **5,000 points on all 114**
* placed in Buy-Limit/Sell-Limit **pairs** around the market

For the 45 pairs placed in the same minute, the half-width between the two
limits is: **median 351 points**, min 249, max 716.

A Buy Limit *below* the market plus a Sell Limit *above* it is a
mean-reversion straddle: it does not chase a breakout, it waits for an
overextension and fades it. The ±1 second jitter around the 5-hour lifetime
shows the orders are deleted by the EA on tick, not by a broker expiry stamp.

This is the "scanning for strong reversal movements" of the description, made
concrete: *fade a ~350-point excursion, give it 5 hours, then walk away*.

---

## 5. Confirmation that entries fade the preceding move

A sparse price series was rebuilt from all 7,640 open and close prices in the
export, and each first leg located inside the preceding window:

| Lookback | Median prior move (points, signed against the trade) | Share that fade the move |
|---|---|---|
| 6 h | −106 | **80.9 %** |
| 12 h | −122 | 75.7 % |
| 24 h | −103 | 63.1 % |

Median position of the entry inside the window range (0 = low, 1 = high):

| Lookback | Buys | Sells |
|---|---|---|
| 6 h | **0.00** | **1.00** |
| 12 h | 0.00 | 1.00 |

Buys are opened at the very bottom of the recent range and sells at the very
top. Combined with §4, the entry rule is:

> **Buy when price has fallen ≥ D points into the low of the recent N-bar
> range; sell when it has risen ≥ D points into the high.**

with D of the order of 150–350 points and N of the order of 6–12 H1 bars.

---

## 6. The four bots

Single-leg positions carry the bot's own, untouched take profit. Bucketing
that distance exposes a small set of configured values, and each value has a
distinct fingerprint:

| TP (points) | n | SL (points) | Entered exactly on the H1 close | In hours 01–06 | Symbols |
|---|---|---|---|---|---|
| **260** | 474 | **5000** (467/472) | 60 % | **73 %** | all three |
| **300** | 123 | 3000 (69), 4900/5600/6300 | **0 %** | 22 % | AUDCAD, NZDCAD |
| **370** (→ 350 from 2025) | 72 (+17 at 350) | 5000 | 25 % | 18 % | AUDCAD |
| **180 / 200 / 140** | 119 / 49 / 52 | 5000 | 18 % | 13 % | NZDCAD / AUDCAD / AUDNZD |

Four families — matching "4 bots … trade independent to each other".

Notes that fix the reconstruction:

* **TP 260 ↔ SL 5000 is an exclusive pairing** (467 of 472). This is the
  workhorse: H1-close market entries, heavily concentrated in the Asian
  session.
* **TP 300 never once landed on an exact H1 boundary** (0 of 123). It cannot
  be a bar-close market order — it is the pending-order/straddle bot.
* The 140 / 180 / 200 group is one bot with a per-symbol target
  (AUDNZD 140, NZDCAD 180, AUDCAD 200).
* Targets drift across the years (370 in 2022-24 → 350 in 2025 → 300 in 2026),
  i.e. the vendor retunes; the defaults shipped here follow the 2024-2026 era.

---

## 7. The averaging grid

When price runs against an open basket, a new leg is added:

| Step | leg 1→2 | 2→3 | 3→4 | 4→5 | 5→6 | 6→7 |
|---|---|---|---|---|---|---|
| Median adverse distance (points) | 268 | 238 | 208 | 202 | 185 | 180 |

So a roughly constant **~250-point grid**, very slightly tightening. Median
time between legs is 8.3 hours — this is a slow, price-triggered add, not a
tick-scalping grid.

Lot progression, ratio of each leg to the previous one:

| Ratio | 2.00 | 1.00 | 3.00 | 1.50 | 1.33 | 1.25 |
|---|---|---|---|---|---|---|
| Count | 772 | 721 | 137 | 85 | 50 | 28 |

Two behaviours coexist: **flat addition (×1)** and **doubling (×2)**, with a
minority at ×3. Different bots, different aggression — both are exposed as
inputs.

---

## 8. The basket exit — the key formula

In **734 of 1,079 multi-leg baskets (68 %) every leg carries one identical
take-profit price**. The EA therefore rewrites the TP of all legs each time it
adds one. Where does it put it?

Testing `TP_basket = breakEven + TP_points × firstLot / totalLots`:

| Assumed TP | within 5 pts | within 15 pts |
|---|---|---|
| 140 | 0.1 % | 3.5 % |
| 180 | 0.0 % | 5.3 % |
| 200 | 0.3 % | 10.2 % |
| **260** | **30.5 %** | **61.9 %** |
| 300 | 20.4 % | 40.2 % |
| 350 | 8.4 % | 20.8 % |
| 370 | 6.7 % | 17.0 % |

Allowing each basket its own best-fitting level from the set above,
**65.3 % of baskets are matched within 10 points**, and the median implied
`TP_points` is 304.

The formula has a plain reading:

> **The basket is closed for exactly the money the first leg was aiming at.**

Adding volume does not raise the goal; it only shortens the distance the
market has to travel to reach it. That is what makes the 95 % basket win rate
possible — and also what makes the tail risk real, because the goal is
defended with a 5,000-point stop rather than a small one.

Worked example (AUDCAD, June 2026, straight from the history):

```
leg 1  Buy 0.01 @ 0.98651   TP 0.98950  <- its own solo target, +299 pts
leg 2  Buy 0.02 @ 0.97752   TP 0.98152  <- the basket target

break-even          = (0.01·0.98651 + 0.02·0.97752) / 0.03 = 0.980517
predicted basket TP = 0.980517 + 0.00300 × 0.01/0.03       = 0.981517
observed                                                     0.98152

both legs closed together at 0.98102 / 0.98104, same second, net +1.58
stops: 0.92350 and 0.92351 - one shared basket stop, not two independent ones
```

This particular basket is one of the 32 % where leg 1 kept its original
target and only the new leg received the basket target; the level itself is
the same either way, which is why measuring it on the newest leg reproduces
the same distribution.

---

## 9. What is reproduced, and what is inferred

**Directly measured from the history (high confidence)**

* three symbols, H1 signal evaluation, flat weekday distribution
* the four TP families and their SL pairings
* 5,000-point stop, one shared stop price per basket
* ~250-point grid step, ×1 / ×2 / ×3 lot progressions, 10-leg cap
* one common basket TP at `BE + TP × firstLot / totalLots`
* the 17:00 limit straddle: ±351 points median, 5.0000 h lifetime, SL 5,000
* entries sit at the extreme of the recent range (median 0.00 / 1.00)

**Inferred, exposed as inputs, and worth tuning (lower confidence)**

* the exact lookback (6 vs 12 H1 bars) and the exact trigger distance —
  the history pins the *shape* (fade at the range extreme after a
  100–350 point run) but a broker price feed is needed to pin the constants
* whether the Asian-session concentration of the TP-260 bot (73 % in hours
  01–06) is an explicit filter or a by-product of when AUD/NZD crosses make
  their extremes. It is shipped as an explicit filter, defaulting to 01–07
* whether the trigger is a fixed point distance or an ATR multiple — the
  straddle half-widths vary between 249 and 716 points, which hints at ATR,
  so both modes are implemented
* the exact SL of the straddle bot: the unfilled pendings all show 5,000
  points, while the filled TP-300 positions mostly show 3,000. The EA
  defaults to 3,000 (the value that actually governed the live risk) and the
  input can be set back to 5,000

**Not recoverable from a trade list**

Anything that never left a trace: a news filter that suppressed entries, a
correlation filter between the two pairs, manual intervention (a handful of
closes across four different bots inside four consecutive seconds on
2026-07-30 look manual), and the vendor's exact indicator arithmetic.

---

## 10. Risk profile of what was rebuilt

This is an averaging system with a 5,000-point stop. Over the sample it
returned +25,089 on an account that started around 36,500, with a 95 % basket
win rate — and it survived a −269 basket and several large balance
adjustments (−36,830 in Oct 2022, −33,388 in May 2022, −12,779 in Mar 2026)
whose nature the export does not identify.

The vendor targets 20–25 % a year on a $15,000 minimum. The default lot of
0.01 with a 10-leg ×1 grid is what the history shows at that account size;
`SFX_LOT_BALANCE` scales it linearly if you run larger. Raising
`LotMultiplier` to 2.0 on all four bots, or `MaxLegs` past 10, changes the
tail risk far more than it changes the expected return.
