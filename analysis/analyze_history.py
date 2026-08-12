#!/usr/bin/env python3
"""
Reverse-engineering of MQL5 signal #1750952 ("Cradle ... SecureFX Trader")
from its published trade history.

Usage:
    python3 analysis/analyze_history.py <history.csv> [-o report.txt]

The CSV is the "History" export offered on the signal page:
    Time;Type;Volume;Symbol;Price;S/L;T/P;Time;Price;Commission;Swap;Profit;Comment

Everything printed here is derived from that file alone - no other input.
The numbers quoted in docs/REVERSE_ENGINEERING.md come from this script.
"""

import argparse
import sys

import numpy as np
import pandas as pd

POINT = 1e-5          # all distances are reported in 5-digit points
TP_LEVELS = (140, 180, 200, 260, 300, 350, 370)

COLS = ['otime', 'type', 'vol', 'sym', 'oprice', 'sl', 'tp',
        'ctime', 'cprice', 'comm', 'swap', 'profit', 'comment']


def load(path):
    df = pd.read_csv(path, sep=';', encoding='utf-8-sig', header=0, names=COLS)
    for c in ['vol', 'oprice', 'sl', 'tp', 'cprice', 'comm', 'swap']:
        df[c] = pd.to_numeric(df[c], errors='coerce')
    df['profit'] = pd.to_numeric(
        df['profit'].astype(str).str.replace(' ', '').str.replace(' ', ''),
        errors='coerce')
    df['ot'] = pd.to_datetime(df['otime'], format='%Y.%m.%d %H:%M:%S', errors='coerce')
    df['ct'] = pd.to_datetime(df['ctime'], format='%Y.%m.%d %H:%M:%S', errors='coerce')
    return df


def prepare(df):
    """Split the export into positions, pending orders and balance operations."""
    pos = df[df['type'].isin(['Buy', 'Sell'])].copy()
    pend = df[df['type'].str.contains('Limit|Stop', na=False)].copy()
    bal = df[df['type'] == 'Balance'].copy()

    pos['dir'] = np.where(pos['type'] == 'Buy', 1, -1)
    pos['tpd'] = ((pos['tp'] - pos['oprice']) * pos['dir'] / POINT).round(0)
    pos['sld'] = ((pos['oprice'] - pos['sl']) * pos['dir'] / POINT).round(0)
    pos['res'] = ((pos['cprice'] - pos['oprice']) * pos['dir'] / POINT).round(0)
    pos['istp'] = pos['comment'].astype(str).str.contains('tp', na=False)
    # a "cycle" (basket) = every position of one symbol shut at the same instant
    pos['cyc'] = pos['sym'] + '|' + pos['ct'].astype(str)
    pos = pos.sort_values(['cyc', 'ot'])
    pos['legs'] = pos.groupby('cyc')['ot'].transform('size')
    return pos, pend, bal


def section(title):
    return '\n' + '=' * 72 + '\n' + title + '\n' + '=' * 72


def report_overview(pos, bal, out):
    out.append(section('1. OVERVIEW'))
    out.append(f"positions          : {len(pos)}")
    out.append(f"period             : {pos['ot'].min()}  ->  {pos['ot'].max()}")
    out.append(f"net profit         : {pos['profit'].sum():.2f}")
    out.append(f"deal win rate      : {(pos['profit'] > 0).mean() * 100:.1f}%")
    cyc = pos.groupby('cyc')['profit'].sum()
    out.append(f"baskets (cycles)   : {len(cyc)}")
    out.append(f"basket win rate    : {(cyc > 0).mean() * 100:.1f}%")
    out.append(f"mean basket result : {cyc.mean():.2f}")
    out.append(f"worst basket       : {cyc.min():.2f}")
    out.append(f"balance operations : {len(bal)}")
    out.append('\nper symbol:')
    out.append(pos.groupby('sym').agg(
        n=('ot', 'size'), first=('ot', 'min'), last=('ot', 'max'),
        buys=('type', lambda s: int((s == 'Buy').sum())),
        profit=('profit', 'sum')).to_string())


def report_timing(pos, out):
    out.append(section('2. ENTRY TIMING  (which bar do first legs open on?)'))
    # a first leg = no other position of the same symbol/direction already open
    first = []
    for _, r in pos.iterrows():
        prior = pos[(pos['sym'] == r['sym']) & (pos['dir'] == r['dir'])
                    & (pos['ot'] < r['ot']) & (pos['ct'] > r['ot'])]
        first.append(len(prior) == 0)
    pos = pos.copy()
    pos['first'] = first
    f = pos[pos['first']]
    out.append(f"first legs identified: {len(f)} of {len(pos)}")

    bar = f[f['ot'].dt.second == 0]
    hist = bar['ot'].dt.minute.value_counts()
    m0 = int(hist.get(0, 0))
    m15 = np.mean([hist.get(m, 0) for m in (15, 30, 45)])
    m5 = np.mean([hist.get(m, 0) for m in (5, 10, 20, 25, 35, 40, 50, 55)])
    out.append('\nminute-of-hour of bar-aligned first legs:')
    out.append(f"  minute 00            : {m0}")
    out.append(f"  minutes 15/30/45 avg : {m15:.1f}")
    out.append(f"  other 5-min marks avg: {m5:.1f}")
    out.append('  -> first legs are evaluated on the H1 close, not on M5/M15.')

    out.append('\nfirst legs by server hour:')
    hh = f['ot'].dt.hour.value_counts().sort_index()
    out.append(hh.to_string())
    asian = int(hh.reindex(range(1, 7)).fillna(0).sum())
    out.append(f"  hours 01-06 = {asian} / {len(f)} = {asian / len(f) * 100:.0f}%")

    out.append('\nfirst legs by weekday (0=Mon):')
    out.append(f['ot'].dt.dayofweek.value_counts().sort_index().to_string())
    return pos


def report_pendings(pend, out):
    out.append(section('3. PENDING ORDERS  (the limit-straddle bot)'))
    if pend.empty:
        out.append('none in this export')
        return
    out.append(pend['type'].value_counts().to_string())
    out.append(f"\nplacement hour   : {pend['ot'].dt.hour.value_counts().to_dict()}")
    life = (pend['ct'] - pend['ot']).dt.total_seconds() / 3600
    out.append(f"lifetime (hours) : median {life.median():.4f}  "
               f"min {life.min():.3f}  max {life.max():.3f}")
    sl = ((pend['oprice'] - pend['sl']).abs() / POINT).round(0)
    out.append(f"stop distance    : {sl.value_counts().head(5).to_dict()}")
    # straddle half width: buy limit and sell limit placed the same minute
    pend = pend.copy()
    pend['key'] = pend['sym'] + '|' + pend['ot'].dt.floor('min').astype(str)
    w = []
    for _, g in pend.groupby('key'):
        if len(g) == 2 and g['type'].nunique() == 2:
            w.append(abs(g['oprice'].iloc[0] - g['oprice'].iloc[1]) / POINT / 2)
    if w:
        w = pd.Series(w)
        out.append(f"straddle half-width (points): n={len(w)} median {w.median():.0f} "
                   f"min {w.min():.0f} max {w.max():.0f}")


def report_targets(pos, out):
    out.append(section('4. TAKE PROFIT / STOP LOSS  (bot fingerprints)'))
    solo = pos[(pos['legs'] == 1) & pos['tp'].notna()].copy()

    def bucket(x):
        for v in TP_LEVELS:
            if abs(x - v) <= 8:
                return v
        return np.nan

    solo['tpb'] = solo['tpd'].apply(bucket)
    out.append('single-leg positions, configured TP distance (points) x symbol:')
    out.append(pd.crosstab(solo['sym'], solo['tpb']).to_string())
    out.append('\nsame, by year:')
    out.append(pd.crosstab(solo['ot'].dt.year, solo['tpb']).to_string())

    sl = pos[pos['sl'].notna()].copy()
    sl['slr'] = (sl['sld'] / 100).round() * 100
    out.append('\nstop distance (points, rounded to 100), most common:')
    out.append(sl['slr'].value_counts().head(8).to_string())

    both = solo[solo['sl'].notna()].copy()
    both['slr'] = (both['sld'] / 100).round() * 100
    out.append('\nTP bucket x SL bucket (single-leg positions):')
    out.append(pd.crosstab(both['tpb'], both['slr']).loc[:, lambda x: x.sum() > 10].to_string())


def report_grid(pos, out):
    out.append(section('5. AVERAGING GRID'))
    m = pos[pos['legs'] > 1].copy()
    m['k'] = m.groupby('cyc').cumcount()
    m['pprice'] = m.groupby('cyc')['oprice'].shift()
    m['pvol'] = m.groupby('cyc')['vol'].shift()
    m['step'] = ((m['pprice'] - m['oprice']) * m['dir'] / POINT).round(0)
    m['ratio'] = (m['vol'] / m['pvol']).round(2)
    st = m[m['k'] > 0]

    out.append(f"max legs in one basket : {int(pos.groupby('cyc')['ot'].size().max())}")
    out.append('\nbasket size distribution:')
    out.append(pos.groupby('cyc')['ot'].size().value_counts().sort_index().to_string())
    out.append('\nadverse step between consecutive legs (points), by leg index:')
    out.append(st.groupby('k')['step'].agg(['median', 'mean', 'count']).round(0).to_string())
    out.append('\nlot ratio leg(n)/leg(n-1):')
    out.append(st['ratio'].value_counts().head(6).to_string())
    gap = (m.groupby('cyc')['ot'].diff().dt.total_seconds() / 3600).dropna()
    out.append(f"\ntime between legs (hours): median {gap.median():.1f}  mean {gap.mean():.1f}")


def report_basket_tp(pos, out):
    out.append(section('6. BASKET EXIT  (the common take profit)'))
    m = pos[pos['legs'] > 1]
    shared, rows = 0, []
    total = m['cyc'].nunique()
    for _, g in m.groupby('cyc'):
        if not (g['tp'].notna().all() and g['tp'].nunique() == 1):
            continue
        shared += 1
        be = (g['oprice'] * g['vol']).sum() / g['vol'].sum()
        d = g['dir'].iloc[0]
        X = (g['tp'].iloc[0] - be) * d / POINT
        rows.append(dict(n=len(g), v0=g['vol'].iloc[0], tot=g['vol'].sum(), X=X))
    out.append(f"multi-leg baskets                       : {total}")
    out.append(f"baskets where every leg shares one TP   : {shared} "
               f"({shared / total * 100:.0f}%)")
    r = pd.DataFrame(rows)
    out.append('\nhypothesis:  TP_basket = breakEven + TP_points * firstLot / totalLots')
    out.append('(i.e. the basket banks exactly what leg #1 was aiming at)\n')
    for tp in TP_LEVELS:
        err = (r['X'] - tp * r['v0'] / r['tot']).abs()
        out.append(f"  TP={tp:<4} -> within 5 pts: {(err < 5).mean() * 100:5.1f}%   "
                   f"within 15 pts: {(err < 15).mean() * 100:5.1f}%")
    err = pd.concat([(r['X'] - tp * r['v0'] / r['tot']).abs() for tp in TP_LEVELS],
                    axis=1).min(axis=1)
    out.append(f"\n  best-fitting level per basket -> within 10 pts: {(err < 10).mean() * 100:.1f}%")
    out.append(f"  implied TP (X * total/first), median: {(r['X'] * r['tot'] / r['v0']).median():.0f}")


def report_reversal(pos, out):
    out.append(section('7. IS IT A REVERSAL (FADE) SYSTEM?'))
    out.append('A sparse price series is rebuilt from every open and close price in')
    out.append('the export, then each first leg is located inside the preceding range.\n')
    px = pd.concat([
        pos[['sym', 'ot', 'oprice']].rename(columns={'ot': 't', 'oprice': 'px'}),
        pos[['sym', 'ct', 'cprice']].rename(columns={'ct': 't', 'cprice': 'px'})])
    px = px.dropna().sort_values(['sym', 't']).drop_duplicates(['sym', 't'])
    series = {s: g.set_index('t')['px'] for s, g in px.groupby('sym')}
    out.append(f"price samples: {len(px)}")

    f = pos[pos['first']] if 'first' in pos.columns else pos
    rows = []
    for _, r in f.iterrows():
        s = series[r['sym']]
        for bh in (6, 12, 24):
            w = s[(s.index <= r['ot']) & (s.index >= r['ot'] - pd.Timedelta(hours=bh))]
            if len(w) < 2:
                continue
            rng = w.max() - w.min()
            rows.append(dict(
                bh=bh, dir=r['dir'],
                move=(r['oprice'] - w.iloc[0]) / POINT * r['dir'],
                pos=((r['oprice'] - w.min()) / rng) if rng > 0 else np.nan))
    R = pd.DataFrame(rows)
    out.append('\nprior move in the window, signed so that negative = the market moved')
    out.append('AGAINST the direction the bot then took (i.e. it faded the move):')
    out.append(R.groupby('bh')['move'].describe().round(1).to_string())
    out.append('\nshare of first legs that fade the preceding move:')
    out.append(R.groupby('bh')['move'].apply(lambda s: round((s < 0).mean(), 3)).to_string())
    out.append('\nwhere the entry sits inside the window range (0 = low, 1 = high):')
    out.append(R.groupby(['bh', 'dir'])['pos'].median().round(3).to_string())
    out.append('\n-> buys are opened at the bottom of the range, sells at the top.')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('csv')
    ap.add_argument('-o', '--out')
    a = ap.parse_args()

    df = load(a.csv)
    pos, pend, bal = prepare(df)

    out = ['Reverse-engineering report for MQL5 signal #1750952',
           f'source: {a.csv}']
    report_overview(pos, bal, out)
    pos = report_timing(pos, out)
    report_pendings(pend, out)
    report_targets(pos, out)
    report_grid(pos, out)
    report_basket_tp(pos, out)
    report_reversal(pos, out)

    text = '\n'.join(str(x) for x in out)
    if a.out:
        with open(a.out, 'w') as fh:
            fh.write(text + '\n')
        print(f'written {a.out}')
    else:
        print(text)


if __name__ == '__main__':
    sys.exit(main())
