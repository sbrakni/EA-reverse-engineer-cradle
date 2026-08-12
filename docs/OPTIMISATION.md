# Why the backtest gave back its gains, and what changed

This document covers the second round of work: diagnosing the single stop-loss
event in the MT5 backtest, removing the design flaw that caused it, and
producing four preset profiles at different risk levels.

---

## 1. What the backtest actually showed

From the uploaded report (`ReportTester53001579.html`, ICMarkets demo,
$10,000, 1:100, AUDCAD chart, 2 symbols):

| | |
|---|---|
| Traded period | 2025-01-09 → 2026-08-10 (~19 months, not the 4.6 years in the header) |
| Net profit | +507.33 |
| Profit factor | 1.29 |
| Positions | 1,360 (66.9 % won) |
| Balance drawdown | 608.53 (5.66 %) |
| Equity drawdown | 692.74 (6.46 %) |
| **Max consecutive losses** | **20 deals, −608.41** |
| History quality | 13 % real ticks |

The whole drawdown *is* that one row. Nineteen months of gains and the single
worst event are the same number, to within a dollar.

## 2. The stop-out, deal by deal

Every one of those 20 deals closed at the same instant, same price:

```
2026-02-11 16:04:54  AUDCAD  0.01  0.96746  -36.84  sl 0.96746
2026-02-11 16:04:54  AUDCAD  0.01  0.96746  -36.84  sl 0.96746
2026-02-11 16:04:54  AUDCAD  0.01  0.96746  -34.98  sl 0.96746
...                                          -20.17  sl 0.96746
                                    total   -608.41
```

Two things are visible in that list.

**The losses come in identical pairs** (−36.84, −36.84, −34.98, −34.98 …).
That is not one basket of 20 legs — it is **two baskets of 10**, Bot 1 and
Bot 2, both long AUDCAD, both filled at the same prices, both stopped by the
same candle. The "4 independent bots" were only independent until they agreed.

**The per-leg losses run from −36.84 down to −20.17.** In points that is about
5,000 down to 2,750 — which is exactly the design flaw:

* the grid adds a leg every 250 points, 10 legs deep → it covers **2,250 points**
* the shared stop sits **5,000 points** from leg 1

So after the grid is exhausted the full 0.10-lot stack rides another 2,750
points to the stop with nothing left to average with. The system takes its
largest position at the worst price and then holds it to the stop. Every
basket that reaches the stop loses roughly ten times what a single leg would.

This never happened in the vendor's own history — their worst basket in four
years was −269.82 — which is why the 5,000-point stop looked harmless when I
measured it. It is harmless right up until it isn't.

## 3. A replica, so the fixes could be measured

MetaTrader will not run here, so the EA's basket logic was reimplemented in
Python (`analysis/_engine.py`) over two years of hourly bars from Yahoo
Finance, with ICMarkets-like spread (1.5–2.0 pips) and the same commission the
report shows (−0.04 per 0.01 lot per side).

Validation against the uploaded run, same window, same settings:

| | MT5 tester | Python replica |
|---|---|---|
| Net profit | +507.33 | +495.31 |
| Worst basket | −608.41 (2 baskets) | −291.04 (1 basket) |
| The event | 2026-02-11 AUDCAD, stopped | **2026-02-11 AUDCAD, stopped** |

Within 2.4 % on net, and it reproduces the failure on the right day for the
right reason. That is enough to rank parameter sets against each other. It is
**not** a substitute for the Strategy Tester: Yahoo bars are indicative mids,
there is no swap, intrabar order is modelled (open → nearest extreme → other
extreme → close), and two years is a short sample.

Reproduce with:

```bash
pip install pandas numpy
python3 analysis/evaluate_presets.py --sl-demo   # the stop-loss comparison
python3 analysis/evaluate_presets.py             # the four profiles
```

## 4. What the broker stop was costing

```
broker_stop    net    cagr  dd_pct  worst_basket  stopped_out
as measured  495.31   3.09    4.18       -291.04            3
       none  953.86   5.91    4.40         -2.92            0
```

Removing it **doubles the return and removes the worst trade entirely**, at
essentially unchanged drawdown. Every basket that hit the stop would have
recovered. This matches your reading of the vendor's own history: no stop was
taken over the whole published period.

### But "no stop" needs a replacement, not nothing

The obvious idea — cut the basket at a small money loss instead — is worse
than the price stop:

| Backstop | Net | Fired |
|---|---|---|
| per-basket cut at 2 % of balance | +399.60 | 2× |
| per-basket cut at 3 % of balance | +302.39 | 2× |
| per-basket cut at 5 % of balance | +953.86 | never |
| no stop at all | +953.86 | — |

A tight money stop cuts the recoveries, which is the only thing this strategy
does well. The distribution says where the line belongs — worst floating loss
of any basket over two years:

```
deepest basket excursion : -361.73  (3.6 % of balance)  -> recovered, closed -2.92
2nd                      : -149.06
3rd                      : -135.93
```

So a backstop **above ~4 %** stays out of the way of normal recoveries while
still capping the tail. That is the design that shipped.

## 5. What changed in the EA

| Change | Why |
|---|---|
| Broker stop defaults to **0 (off)** on all four bots | It only ever fired at maximum exposure; disabling it doubled return |
| **`InpMaxBasketLossPct`** — cut one basket at *n* % of balance | Bounds a single basket in money, which a price stop does not do once the grid is deep |
| **`InpMaxPortfolioLoss`** — flatten everything at *n* % combined | Up to **7 baskets run at once**, so a per-basket cap alone still allows a 7× cluster loss. This is the real account-level bound |
| **`InpMaxSameDirBaskets` = 1** | Directly prevents the Bot 1 + Bot 2 pile-up that doubled the February loss |
| `InpMaxBasketLots` | Optional hard ceiling on basket volume |
| `Bx_GridFactor` | Widening grid, so deeper legs cover more ground |

The portfolio backstop **never fired** in two years on any profile — it costs
nothing in normal conditions and is the thing that stops a bad week from
becoming a terminal one.

## 6. Parameter search

420 random configurations, scored on an in-sample window
(2024-08 → 2025-11) and confirmed on out-of-sample (2025-12 → 2026-08).
405 were profitable in both. Median effect of each knob on the *worse* of the
two periods' CAGR:

| Knob | Result |
|---|---|
| Tolerance from range extreme | 60 (9.5) > 40 (8.7) > 20 (6.7) > 10 (5.0) — the original 20 was too strict |
| Lot multiplier | 2.0 (8.7) > 1.5 (7.4) > 1.0 (5.9) — but this is the martingale dial, see §8 |
| Grid step | 150 (9.0) > 200 (7.4) > 250 (6.4) — tighter grid recovers sooner |
| Session filter on Bot 1 | **off** (8.1) > on, 01–07 (5.9) — the Asian-hours filter was costing more than it saved |
| Third symbol (AUDNZD) | **on** (7.7) > off (5.9) — the vendor traded it too |
| Lookback | 8 (8.0) ≈ 6 (7.3) > 12 (6.9) > 24 (5.6) |
| Min move | 80 (9.0) > 100–120 (7.3) > 200 (5.9) > 250 (5.4) |
| Max legs | 6–8 (7.2) > 10 (6.8) > 15 (5.9) |
| Bot 2 moved off AUDCAD | slightly better (7.2 vs 6.6) — less correlated with Bot 1 |

## 7. The four presets

`MQL5/Presets/*.set`, generated by `analysis/make_presets.py` straight from
the EA's input list so they cannot drift. Two years, $10,000, 0.01 base lot:

| Profile | CAGR | in-sample | out-of-sample | Max DD | Trades | Worst basket | Basket cap | Portfolio cap | **Lots in a full basket** |
|---|---|---|---|---|---|---|---|---|---|
| Original | 4.99 % | 6.19 | 4.05 | 9.46 % | 627 | +0.54 | 6 % | 12 % | 0.10 |
| Conservative | 13.21 % | 14.08 | 13.93 | 3.89 % | 1,861 | +0.56 | 4 % | 8 % | **0.06** |
| **Balanced** (shipped default) | 17.74 % | 18.57 | 21.76 | 8.01 % | 2,152 | −0.41 | 6 % | 12 % | 0.21 |
| Aggressive | 25.70 % | 27.68 | 31.43 | 1.01 % | 3,076 | −3.75 | 8 % | 18 % | **2.55** |

All four hold up out of sample, and all four beat the 4.99 % the measured
settings produce.

## 8. Read that last column before choosing

**Aggressive shows the lowest drawdown in the table and has by far the highest
risk.** That is not a contradiction — it is what a martingale looks like on a
sample where the tail did not occur. With a 2.0 multiplier and 8 legs, one
basket that fills completely is **2.55 lots per 0.01 of base lot**: on a
$10,000 account that is roughly $170,000 of notional in a single basket, and
the backtest never got past 6 legs. The 1.01 % drawdown is a statement about
the last two years, not about the strategy.

Conservative's 0.06 lots is the same number for a flat 1.0 multiplier. It
earns half as much and cannot produce that failure at all.

Rough worst case for each profile: the portfolio cap (8 / 12 / 18 % of
balance) plus slippage on the exit. That is the number to size the account
against — not the drawdown column.

Two years is a short sample, hourly bars are not ticks, and none of this is
out-of-sample in the sense that matters (it is all the same market regime).
Run each preset in the Strategy Tester on your own broker's data before
committing to one, and start on demo.
