"""
Python replica of CradleSR_Reversal, used to size the risk settings and the
preset profiles without needing MetaTrader.

It reproduces the EA's basket logic leg for leg: fade entry at the range
extreme, adverse-step grid, one common basket take profit at
    breakEven + TP * firstLot / totalLots,
optional broker stop, per-basket money backstop and portfolio backstop.

Validation: run against the same window as the uploaded MT5 report it returns
+495 net vs the tester's +507, and reproduces the 2026-02-11 AUDCAD stop-out
that the report shows. Good enough to rank parameter sets; not a substitute
for the Strategy Tester on your own broker feed.

Price data: hourly bars from Yahoo Finance (indicative mid, no swap).
"""
import json
import os
import urllib.request

import numpy as np
import pandas as pd

PT = 1e-5
SPREAD = {'AUDCAD': 15, 'NZDCAD': 20, 'AUDNZD': 20}       # 5-digit points, ICMarkets Raw-ish
COMM_PER_LOT_SIDE = 4.0                      # USD, matches the -0.04 / 0.01 lot in the report


SYMS = ('AUDCAD', 'NZDCAD', 'AUDNZD', 'USDCAD', 'NZDUSD')
CACHE = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'pxcache')


def fetch(sym):
    """Download 2 years of hourly bars, cached on disk."""
    os.makedirs(CACHE, exist_ok=True)
    path = os.path.join(CACHE, f'{sym}.json')
    if not os.path.exists(path):
        url = (f'https://query2.finance.yahoo.com/v8/finance/chart/{sym}=X'
               '?interval=1h&range=2y')
        req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
        with urllib.request.urlopen(req, timeout=60) as r:
            open(path, 'wb').write(r.read())
    return path


def load_px():
    out = {}
    for s in SYMS:
        d = json.load(open(fetch(s)))['chart']['result'][0]
        q = d['indicators']['quote'][0]
        df = pd.DataFrame({'t': pd.to_datetime(d['timestamp'], unit='s', utc=True),
                           'o': q['open'], 'h': q['high'], 'l': q['low'], 'c': q['close']}).dropna()
        df = df.drop_duplicates('t').sort_values('t').reset_index(drop=True)
        tz = df['t'].dt.tz_convert('Europe/Athens').dt.strftime('%Z')
        df['st'] = df['t'].dt.tz_localize(None) + pd.to_timedelta(np.where(tz == 'EEST', 3, 2), unit='h')
        out[s] = df
    return out


def default_bots():
    """The configuration that produced the uploaded MT5 report."""
    return [
        dict(name='Bot1-core', mode='market', symbols=['AUDCAD', 'NZDCAD'],
             lookback=12, minmove=150, tol=20, start_hour=1, end_hour=7,
             tp=260, sl=5000, grid=250, gfactor=1.0, mult=1.0, maxlegs=10,
             lot=0.01, maxloss_pct=0.0),
        dict(name='Bot2-wide', mode='market', symbols=['AUDCAD'],
             lookback=12, minmove=200, tol=20, start_hour=0, end_hour=24,
             tp=370, sl=5000, grid=250, gfactor=1.0, mult=1.0, maxlegs=10,
             lot=0.01, maxloss_pct=0.0),
        dict(name='Bot3-fast', mode='market', symbols=['NZDCAD'],
             lookback=6, minmove=120, tol=20, start_hour=0, end_hour=24,
             tp=180, sl=5000, grid=250, gfactor=1.0, mult=2.0, maxlegs=8,
             lot=0.01, maxloss_pct=0.0),
        dict(name='Bot4-straddle', mode='straddle', symbols=['AUDCAD', 'NZDCAD'],
             straddle_hour=17, dist=350, expiry_h=5.0,
             tp=300, sl=3000, grid=600, gfactor=1.0, mult=2.0, maxlegs=8,
             lot=0.01, maxloss_pct=0.0),
    ]


class Basket:
    __slots__ = ('legs', 'dir', 'tp', 'sl', 'opened', 'mae', 'maxlegs_used')

    def __init__(self, d, t):
        self.legs = []          # (entry_price, volume)
        self.dir = d
        self.tp = None
        self.sl = None
        self.opened = t
        self.mae = 0.0
        self.maxlegs_used = 0

    @property
    def vol(self):
        return sum(v for _, v in self.legs)

    @property
    def be(self):
        tv = self.vol
        return sum(p * v for p, v in self.legs) / tv if tv else 0.0

    @property
    def worst(self):
        if self.dir > 0:
            return min(p for p, _ in self.legs)
        return max(p for p, _ in self.legs)

    def money(self, px, qrate):
        """Floating P/L in USD. qrate = quote-currency units per USD."""
        q = sum((px - p) * self.dir * v * 100000 for p, v in self.legs)
        return q / qrate


def run(bots, px, balance0=10000.0, start=None, end=None, port_cap=0.0):
    bars = {s: px[s] for s in ('AUDCAD', 'NZDCAD', 'AUDNZD') if s in px}
    tl = sorted(set().union(*[set(bars[s]['t']) for s in bars]))
    if start is not None:
        tl = [t for t in tl if t >= start]
    if end is not None:
        tl = [t for t in tl if t <= end]

    idx = {s: {t: i for i, t in enumerate(bars[s]['t'])} for s in bars}
    arr = {s: bars[s][['o', 'h', 'l', 'c']].to_numpy() for s in bars}
    stime = {s: bars[s]['st'].to_numpy() for s in bars}
    ti = pd.DatetimeIndex(tl)
    usdcad = px['USDCAD'].set_index('t')['c'].reindex(ti).ffill().bfill().to_numpy()
    nzdusd = px['NZDUSD'].set_index('t')['c'].reindex(ti).ffill().bfill().to_numpy()
    qrate = {'AUDCAD': usdcad, 'NZDCAD': usdcad, 'AUDNZD': 1.0 / nzdusd}

    balance = balance0
    equity_curve = []
    trades = []                      # (close_time, bot, symbol, legs, pnl, reason)
    open_b = {}                      # (bot, sym) -> Basket
    pend = {}                        # (bot, sym) -> (buy_px, sell_px, expiry_time, sl_b, sl_s)

    for k, t in enumerate(tl):
        for bi, b in enumerate(bots):
            for sym in b['symbols']:
                if t not in idx[sym]:
                    continue
                i = idx[sym][t]
                o, hi, lo, c = arr[sym][i]
                st = pd.Timestamp(stime[sym][i])
                key = (bi, sym)
                sp = SPREAD[sym] * PT
                usdcad = qrate[sym][k]
                cost = lambda v: COMM_PER_LOT_SIDE * v * 2      # round turn, USD

                # ---- path model: o -> nearest extreme -> other -> c
                path = [o, lo, hi, c] if c >= o else [o, hi, lo, c]

                bk = open_b.get(key)
                # ---------- manage an open basket ----------
                if bk is not None:
                    closed = False
                    for seg in range(3):
                        p1, p2 = path[seg], path[seg + 1]
                        if closed:
                            break
                        # adverse move (down for long)
                        while True:
                            if bk.dir > 0:
                                adverse_lvl = bk.worst - b['grid'] * (b['gfactor'] ** max(0, len(bk.legs) - 1)) * PT
                                hit_grid = len(bk.legs) < b['maxlegs'] and min(p1, p2) <= adverse_lvl <= max(p1, p2)
                            else:
                                adverse_lvl = bk.worst + b['grid'] * (b['gfactor'] ** max(0, len(bk.legs) - 1)) * PT
                                hit_grid = len(bk.legs) < b['maxlegs'] and min(p1, p2) <= adverse_lvl <= max(p1, p2)
                            if not hit_grid:
                                break
                            v = round(b['lot'] * (b['mult'] ** len(bk.legs)), 2)
                            fill = adverse_lvl + (sp if bk.dir > 0 else -sp)
                            bk.legs.append((fill, v))
                            bk.tp = bk.be + bk.dir * b['tp'] * PT * (bk.legs[0][1] / bk.vol)

                        # hard stop
                        if b['sl'] > 0:
                            slp = bk.legs[0][0] - bk.dir * b['sl'] * PT
                            if min(p1, p2) <= slp <= max(p1, p2):
                                pnl = bk.money(slp, usdcad) - cost(bk.vol)
                                balance += pnl
                                trades.append((t, b['name'], sym, len(bk.legs), pnl, 'sl', bk.mae, (t-bk.opened).total_seconds()/3600))
                                open_b.pop(key); closed = True; break

                        # soft money stop
                        if b.get('maxloss_pct', 0) > 0:
                            worst_px = min(p1, p2) if bk.dir > 0 else max(p1, p2)
                            if bk.money(worst_px, usdcad) <= -b['maxloss_pct'] / 100.0 * balance:
                                pnl = bk.money(worst_px, usdcad) - cost(bk.vol)
                                balance += pnl
                                trades.append((t, b['name'], sym, len(bk.legs), pnl, 'softstop', bk.mae, (t-bk.opened).total_seconds()/3600))
                                open_b.pop(key); closed = True; break

                        worst_px = min(p1, p2) if bk.dir > 0 else max(p1, p2)
                        bk.mae = min(bk.mae, bk.money(worst_px, usdcad))
                        bk.maxlegs_used = max(bk.maxlegs_used, len(bk.legs))

                        # take profit
                        if bk.tp is not None and min(p1, p2) <= bk.tp <= max(p1, p2):
                            pnl = bk.money(bk.tp, usdcad) - cost(bk.vol)
                            balance += pnl
                            trades.append((t, b['name'], sym, len(bk.legs), pnl, 'tp', bk.mae, (t-bk.opened).total_seconds()/3600))
                            open_b.pop(key); closed = True; break
                    if not closed:
                        pass

                # ---------- pending straddle ----------
                if b['mode'] == 'straddle':
                    pr = pend.get(key)
                    if pr is not None and key not in open_b:
                        bpx, spx, exp, _, _ = pr
                        if lo <= bpx <= hi:
                            nb = Basket(1, t); nb.legs.append((bpx + sp, b['lot']))
                            nb.tp = nb.be + b['tp'] * PT
                            open_b[key] = nb; pend.pop(key)
                        elif lo <= spx <= hi:
                            nb = Basket(-1, t); nb.legs.append((spx - sp, b['lot']))
                            nb.tp = nb.be - b['tp'] * PT
                            open_b[key] = nb; pend.pop(key)
                        elif t >= exp:
                            pend.pop(key)
                    elif pr is not None:
                        pend.pop(key)
                    if key not in open_b and key not in pend and st.hour == b['straddle_hour'] and st.weekday() < 5:
                        d = b['dist'] * PT
                        pend[key] = (c - d, c + d, t + pd.Timedelta(hours=b['expiry_h']), 0, 0)
                    continue

                # ---------- market entry ----------
                if key in open_b:
                    continue
                if not (b['start_hour'] == b['end_hour'] or
                        (b['start_hour'] < b['end_hour'] and b['start_hour'] <= st.hour < b['end_hour']) or
                        (b['start_hour'] > b['end_hour'] and (st.hour >= b['start_hour'] or st.hour < b['end_hour']))):
                    continue
                if st.weekday() >= 5:
                    continue
                n = b['lookback']
                if i < n:
                    continue
                w = arr[sym][i - n + 1:i + 1]
                whi, wlo, anchor = w[:, 1].max(), w[:, 2].min(), w[0, 0]
                tol = b['tol'] * PT
                trig = b['minmove'] * PT
                sig = 0
                if (anchor - c) >= trig and c <= wlo + tol:
                    sig = 1
                elif (c - anchor) >= trig and c >= whi - tol:
                    sig = -1
                if sig:
                    nb = Basket(sig, t)
                    nb.legs.append((c + sig * sp, b['lot']))
                    nb.tp = nb.be + sig * b['tp'] * PT
                    open_b[key] = nb

        # portfolio-level cap: flatten everything if the combined floating
        # loss crosses the budget. This is what actually bounds the tail when
        # several bots are underwater at once.
        if port_cap > 0 and open_b:
            tot = 0.0
            for (bi2, sym2), bk2 in open_b.items():
                if t in idx[sym2]:
                    o3, h3, l3, c3 = arr[sym2][idx[sym2][t]]
                    tot += bk2.money(l3 if bk2.dir > 0 else h3, qrate[sym2][k])
            if tot <= -port_cap / 100.0 * balance:
                for (bi2, sym2), bk2 in list(open_b.items()):
                    if t not in idx[sym2]:
                        continue
                    o3, h3, l3, c3 = arr[sym2][idx[sym2][t]]
                    px_ = l3 if bk2.dir > 0 else h3
                    pnl = bk2.money(px_, qrate[sym2][k]) - COMM_PER_LOT_SIDE * bk2.vol * 2
                    balance += pnl
                    trades.append((t, bots[bi2]['name'], sym2, len(bk2.legs), pnl, 'portcap',
                                   bk2.mae, (t - bk2.opened).total_seconds() / 3600))
                    open_b.pop((bi2, sym2))

        # equity mark - every bar, using each bar's adverse extreme so the
        # curve reflects what the account actually went through intrabar
        fl = 0.0
        flw = 0.0
        vol = 0.0
        for (bi, sym), bk in open_b.items():
            if t in idx[sym]:
                o2, h2, l2, c2 = arr[sym][idx[sym][t]]
                qr = qrate[sym][k]
                fl += bk.money(c2, qr)
                flw += bk.money(l2 if bk.dir > 0 else h2, qr)
                vol += bk.vol
        equity_curve.append((t, balance, balance + fl, balance + flw, vol, len(open_b)))

    tr = pd.DataFrame(trades, columns=['t', 'bot', 'sym', 'legs', 'pnl', 'why', 'mae', 'hours'])
    eq = pd.DataFrame(equity_curve, columns=['t', 'balance', 'equity', 'eq_low', 'lots', 'nbaskets'])
    return tr, eq, balance, open_b


def stats(tr, eq, bal0=10000.0):
    if len(tr) == 0:
        return dict(net=0, trades=0, pf=0, dd=0, ddpct=0, win=0, worst=0)
    net = tr['pnl'].sum()
    gp = tr[tr['pnl'] > 0]['pnl'].sum()
    gl = -tr[tr['pnl'] < 0]['pnl'].sum()
    peak = eq['equity'].cummax()
    dd = (peak - eq['eq_low'])
    ddp = (dd / peak * 100).max()
    yrs = (eq['t'].iloc[-1] - eq['t'].iloc[0]).days / 365.25
    return dict(net=round(net, 2), trades=len(tr),
                pf=round(gp / gl, 3) if gl > 0 else np.inf,
                dd=round(dd.max(), 2), ddpct=round(ddp, 2),
                win=round((tr['pnl'] > 0).mean() * 100, 1),
                worst=round(tr['pnl'].min(), 2),
                maxlots=round(eq['lots'].max(), 2),
                maxbaskets=int(eq['nbaskets'].max()),
                maxfloat=round((eq['eq_low'] - bal0).min(), 2),
                cagr=round(((bal0 + net) / bal0) ** (1 / yrs) * 100 - 100, 2) if yrs > 0 else 0)
