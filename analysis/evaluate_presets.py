#!/usr/bin/env python3
"""
Score the shipped presets on 2 years of hourly data.

    python3 analysis/evaluate_presets.py            # all profiles
    python3 analysis/evaluate_presets.py --sl-demo  # what the broker stop cost

Price data is downloaded once into analysis/pxcache/. The engine is a replica
of the EA - see _engine.py for what it does and does not model.
"""
import argparse
import copy

import pandas as pd

import _engine as bt
from make_presets import BASE_TP, PROFILES

IS = (pd.Timestamp('2024-08-12', tz='UTC'), pd.Timestamp('2025-11-30', tz='UTC'))
OOS = (pd.Timestamp('2025-12-01', tz='UTC'), pd.Timestamp('2026-08-10', tz='UTC'))


def build(name):
    """Turn a preset profile into the engine's bot list."""
    p = PROFILES[name]
    b = copy.deepcopy(bt.default_bots())
    three = ['AUDCAD', 'NZDCAD', 'AUDNZD']
    b[0]['symbols'] = three if p['three'] else ['AUDCAD', 'NZDCAD']
    b[1]['symbols'] = ['NZDCAD'] if p['decor'] else ['AUDCAD']
    b[2]['symbols'] = ['AUDNZD'] if p['three'] else ['NZDCAD']
    b[3]['symbols'] = three if p['three'] else ['AUDCAD', 'NZDCAD']
    for tag, x in zip(('B1', 'B2', 'B3', 'B4'), b):
        x['sl'] = 0
        x['maxloss_pct'] = p['basket_loss']
        x['grid'] = p['grid']
        x['gfactor'] = p['gfac']
        x['maxlegs'] = p['legs']
        x['mult'] = p['mult']
        x['tp'] = int(round(BASE_TP[tag] * p['tpscale']))
        if x['mode'] == 'market':
            x['lookback'] = p['lb']
            x['minmove'] = p['mm']
            x['tol'] = p['tol']
    b[0]['start_hour'], b[0]['end_hour'] = (1, 7) if p['hours'] else (0, 24)
    b[3]['dist'] = p['dist']
    return b


def score(name, px, a, c):
    p = PROFILES[name]
    tr, eq, _, _ = bt.run(build(name), px, start=a, end=c, port_cap=p['port_loss'])
    s = bt.stats(tr, eq)
    s['legs_used'] = int(tr['legs'].max()) if len(tr) else 0
    s['theo_lots'] = round(sum(0.01 * (p['mult'] ** k) for k in range(p['legs'])), 2)
    return s


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--sl-demo', action='store_true',
                    help='show the cost of the original 5000-point broker stop')
    a = ap.parse_args()
    px = bt.load_px()

    if a.sl_demo:
        rows = []
        for keep in (True, False):
            # keep=True  -> the stops actually measured in the signal (5000/5000/5000/3000)
            # keep=False -> no broker stop at all, which is how the EA now ships
            b = copy.deepcopy(bt.default_bots())
            if not keep:
                for x in b:
                    x['sl'] = 0
            tr, eq, _, _ = bt.run(b, px, start=pd.Timestamp('2025-01-09', tz='UTC'))
            s = bt.stats(tr, eq)
            rows.append(dict(broker_stop='as measured' if keep else 'none',
                             net=s['net'], cagr=s['cagr'],
                             dd_pct=s['ddpct'], worst_basket=s['worst'],
                             stopped_out=int((tr['why'] == 'sl').sum())))
        print(pd.DataFrame(rows).to_string(index=False))
        return

    rows = []
    for name in PROFILES:
        full = score(name, px, IS[0], OOS[1])
        i = score(name, px, *IS)
        o = score(name, px, *OOS)
        rows.append(dict(profile=name, cagr=full['cagr'], cagr_is=i['cagr'],
                         cagr_oos=o['cagr'], dd_pct=full['ddpct'],
                         trades=full['trades'], worst_basket=full['worst'],
                         max_lots=full['maxlots'], legs_used=full['legs_used'],
                         theo_lots=full['theo_lots'],
                         basket_cap=PROFILES[name]['basket_loss'],
                         port_cap=PROFILES[name]['port_loss']))
    pd.set_option('display.width', 250)
    print(pd.DataFrame(rows).to_string(index=False))
    print('\ntheo_lots = total volume of ONE basket if every leg fills, per 0.01 base lot.')
    print('That column, not dd_pct, is the tail risk of a martingale profile.')


if __name__ == '__main__':
    main()
