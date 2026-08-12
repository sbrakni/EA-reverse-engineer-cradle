//+------------------------------------------------------------------+
//|                                                 ReversalBot.mqh   |
//|   Reconstructed engine for the "Cradle SR / SecureFX Trader"      |
//|   family of reversal bots (MQL5).                                 |
//|                                                                   |
//|   One instance of CReversalBot == one independent "bot".          |
//|   Each instance owns its own magic number, its own symbol list    |
//|   and its own basket state, so several instances can run on the   |
//|   same chart and the same symbols without interfering.            |
//|                                                                   |
//|   Behaviour reproduced from the published trade history:          |
//|     * fade entries at the extreme of an N-bar range               |
//|     * fixed take profit / very wide protective stop               |
//|     * averaging grid, adverse-step triggered                      |
//|     * one common basket take profit recomputed on every add,      |
//|       placed so the basket earns what leg #1 would have earned    |
//+------------------------------------------------------------------+
#property copyright "Reverse-engineering study"

#include <Trade\Trade.mqh>

//--- how a bot opens its first leg
enum ENUM_SFX_ENTRY
  {
   SFX_ENTRY_MARKET   = 0,  // Market order on bar close when the fade signal fires
   SFX_ENTRY_STRADDLE = 1   // Buy Limit / Sell Limit straddle placed at a fixed hour
  };

//--- how the trigger distance is measured
enum ENUM_SFX_TRIGGER
  {
   SFX_TRIG_POINTS = 0,     // Fixed number of points
   SFX_TRIG_ATR    = 1      // ATR multiple
  };

//--- how the base lot is derived
enum ENUM_SFX_LOT
  {
   SFX_LOT_FIXED   = 0,     // Always BaseLot
   SFX_LOT_BALANCE = 1      // BaseLot for every BalancePerLot of account balance
  };

//+------------------------------------------------------------------+
//| Shared registry, so the bots can see each other's exposure.       |
//|                                                                   |
//| The 2026-02-11 stop-out in the first backtest happened because    |
//| two bots held the same direction on the same symbol and were      |
//| stopped by the same candle. Independent bots are only independent |
//| until they agree.                                                 |
//+------------------------------------------------------------------+
long g_sfxMagics[];

void SFXRegisterMagic(const long m)
  {
   for(int i=0; i<ArraySize(g_sfxMagics); i++)
      if(g_sfxMagics[i] == m)
         return;
   int n = ArraySize(g_sfxMagics);
   ArrayResize(g_sfxMagics,n+1);
   g_sfxMagics[n] = m;
  }

bool SFXIsOurMagic(const long m)
  {
   for(int i=0; i<ArraySize(g_sfxMagics); i++)
      if(g_sfxMagics[i] == m)
         return(true);
   return(false);
  }

//--- how many distinct bots already hold this direction on this symbol
int SFXCountDirBaskets(const string sym,const int dir)
  {
   long seen[];
   int  n = 0;
   for(int i=PositionsTotal()-1; i>=0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != sym)
         continue;
      long m = PositionGetInteger(POSITION_MAGIC);
      if(!SFXIsOurMagic(m))
         continue;
      int d = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
      if(d != dir)
         continue;
      bool dup = false;
      for(int k=0; k<n; k++)
         if(seen[k] == m)
           {
            dup = true;
            break;
           }
      if(dup)
         continue;
      ArrayResize(seen,n+1);
      seen[n] = m;
      n++;
     }
   return(n);
  }

//+------------------------------------------------------------------+
//| One independent reversal bot                                     |
//+------------------------------------------------------------------+
class CReversalBot
  {
private:
   CTrade            m_trade;
   string            m_name;
   string            m_syms[];
   datetime          m_lastBar[];        // last processed bar time, per symbol
   datetime          m_straddleAt[];     // when the current straddle was placed
   datetime          m_straddleDay[];    // day on which a straddle was last placed
   int               m_atrHandle[];      // ATR indicator handle, per symbol
   bool              m_ready;

   //--- helpers
   double            PointNorm(const string sym) const;
   double            PtsToPrice(const string sym,const double pts) const;
   double            NormVolume(const string sym,double vol) const;
   double            NormPrice(const string sym,const double price) const;
   bool              SpreadOK(const string sym) const;
   bool              SessionOK(const datetime t) const;
   bool              NewBar(const int idx);
   double            BaseLot(const string sym) const;
   double            TriggerDistance(const string sym,const int idx);
   int               FadeSignal(const string sym,const int idx);

   bool              CollectBasket(const string sym,int &count,int &dir,double &totVol,
                                   double &breakEven,double &firstVol,double &firstPrice,
                                   double &worstPrice,double &profit);
   void              SyncBasket(const string sym,const int dir,const double totVol,
                                const double breakEven,const double firstVol,const double firstPrice);
   void              CloseBasket(const string sym);
   void              AddLeg(const string sym,const int dir,const double vol);
   void              OpenFirstLeg(const string sym,const int dir);
   double            TargetMoney(const string sym,const double firstVol) const;

   int               CountPendings(const string sym) const;
   void              PlaceStraddle(const string sym,const int idx);
   void              ExpirePendings(const string sym,const int idx);

public:
                     CReversalBot(void);

   //--- configuration (assigned by the EA before Init)
   bool              Enabled;
   long              Magic;
   string            Symbols;             // comma separated
   ENUM_TIMEFRAMES   Timeframe;
   ENUM_SFX_ENTRY    EntryMode;

   //--- fade signal
   int               LookbackBars;
   ENUM_SFX_TRIGGER  TriggerMode;
   int               MinMovePoints;
   int               AtrPeriod;
   double            AtrMult;
   int               ExtremeTolerance;    // how close to the range extreme the close must be

   //--- straddle mode
   int               StraddleHour;        // server hour at which the pair of limits is placed
   int               StraddleDistance;    // points either side of the reference price
   double            StraddleExpiryHours; // pending orders are deleted after this many hours

   //--- session filter
   int               StartHour;
   int               EndHour;
   string            TradeDays;           // e.g. "12345" (1=Mon .. 5=Fri)

   //--- exits
   int               TakeProfitPoints;
   int               StopLossPoints;      // 0 = no broker-side stop at all
   bool              CommonStopLoss;      // all legs share leg #1's stop price
   bool              UseMoneyClose;       // also close at market once the money target is reached

   //--- risk backstops (these, not the price stop, bound the damage)
   double            MaxBasketLossPct;    // close the basket at this % of balance lost (0 = off)
   double            MaxBasketLots;       // stop adding legs above this total volume (0 = off)
   int               MaxSameDirBaskets;   // how many bots may hold one direction on one symbol (0 = off)

   //--- averaging grid
   int               GridStepPoints;
   double            GridStepFactor;      // step multiplier per additional leg
   double            LotMultiplier;
   int               MaxLegs;

   //--- money management
   ENUM_SFX_LOT      LotMode;
   double            BaseLotSize;
   double            BalancePerLot;
   double            MaxLotCap;

   //--- execution
   int               MaxSpreadPoints;
   ulong             Slippage;

   bool              Init(const string name);
   void              Deinit(void);
   void              Process(void);
   int               SymbolCount(void) const { return ArraySize(m_syms); }
   string            SymbolAt(const int i) const { return m_syms[i]; }
  };

//+------------------------------------------------------------------+
CReversalBot::CReversalBot(void)
  {
   m_name              = "bot";
   m_ready             = false;
   Enabled             = true;
   Magic               = 0;
   Symbols             = "";
   Timeframe           = PERIOD_H1;
   EntryMode           = SFX_ENTRY_MARKET;
   LookbackBars        = 12;
   TriggerMode         = SFX_TRIG_POINTS;
   MinMovePoints       = 150;
   AtrPeriod           = 24;
   AtrMult             = 1.0;
   ExtremeTolerance    = 20;
   StraddleHour        = 17;
   StraddleDistance    = 350;
   StraddleExpiryHours = 5.0;
   StartHour           = 0;
   EndHour             = 24;
   TradeDays           = "12345";
   TakeProfitPoints    = 260;
   StopLossPoints      = 5000;
   CommonStopLoss      = true;
   UseMoneyClose       = true;
   MaxBasketLossPct    = 6.0;
   MaxBasketLots       = 0.0;
   MaxSameDirBaskets   = 1;
   GridStepPoints      = 250;
   GridStepFactor      = 1.0;
   LotMultiplier       = 1.0;
   MaxLegs             = 10;
   LotMode             = SFX_LOT_FIXED;
   BaseLotSize         = 0.01;
   BalancePerLot       = 15000.0;
   MaxLotCap           = 10.0;
   MaxSpreadPoints     = 60;
   Slippage            = 30;
  }

//+------------------------------------------------------------------+
//| Parse the symbol list, warm up per-symbol state                   |
//+------------------------------------------------------------------+
bool CReversalBot::Init(const string name)
  {
   m_name = name;
   if(!Enabled)
      return(true);

   string list = Symbols;
   StringReplace(list," ","");
   string parts[];
   int n = StringSplit(list,',',parts);
   if(n <= 0)
     {
      PrintFormat("%s: empty symbol list",m_name);
      return(false);
     }

   ArrayResize(m_syms,0);
   for(int i=0; i<n; i++)
     {
      if(StringLen(parts[i]) == 0)
         continue;
      if(!SymbolSelect(parts[i],true))
        {
         PrintFormat("%s: symbol %s not available, skipped",m_name,parts[i]);
         continue;
        }
      int k = ArraySize(m_syms);
      ArrayResize(m_syms,k+1);
      m_syms[k] = parts[i];
     }

   int cnt = ArraySize(m_syms);
   if(cnt == 0)
     {
      PrintFormat("%s: no tradable symbol found in '%s'",m_name,Symbols);
      return(false);
     }

   ArrayResize(m_lastBar,cnt);
   ArrayResize(m_straddleAt,cnt);
   ArrayResize(m_straddleDay,cnt);
   ArrayResize(m_atrHandle,cnt);
   for(int i=0; i<cnt; i++)
     {
      m_lastBar[i]     = 0;
      m_straddleAt[i]  = 0;
      m_straddleDay[i] = 0;
      m_atrHandle[i]   = (TriggerMode == SFX_TRIG_ATR)
                         ? iATR(m_syms[i],Timeframe,AtrPeriod) : INVALID_HANDLE;
      if(TriggerMode == SFX_TRIG_ATR && m_atrHandle[i] == INVALID_HANDLE)
         PrintFormat("%s: cannot create ATR handle for %s",m_name,m_syms[i]);
     }

   SFXRegisterMagic(Magic);
   m_trade.SetExpertMagicNumber(Magic);
   m_trade.SetDeviationInPoints(Slippage);
   m_trade.SetAsyncMode(false);
   m_trade.LogLevel(LOG_LEVEL_ERRORS);

   m_ready = true;
   PrintFormat("%s: initialised on %d symbol(s), magic %I64d",m_name,cnt,Magic);
   return(true);
  }

//+------------------------------------------------------------------+
void CReversalBot::Deinit(void)
  {
   for(int i=0; i<ArraySize(m_atrHandle); i++)
      if(m_atrHandle[i] != INVALID_HANDLE)
         IndicatorRelease(m_atrHandle[i]);
  }

//+------------------------------------------------------------------+
//| 5-digit equivalent point, so all point inputs mean the same thing |
//| whether the broker quotes 3/5 digits or 2/4 digits.               |
//+------------------------------------------------------------------+
double CReversalBot::PointNorm(const string sym) const
  {
   double pt  = SymbolInfoDouble(sym,SYMBOL_POINT);
   int    dig = (int)SymbolInfoInteger(sym,SYMBOL_DIGITS);
   if(dig == 3 || dig == 5)
      return(pt);
   return(pt / 10.0);
  }

double CReversalBot::PtsToPrice(const string sym,const double pts) const
  {
   return(pts * PointNorm(sym));
  }

double CReversalBot::NormPrice(const string sym,const double price) const
  {
   int dig = (int)SymbolInfoInteger(sym,SYMBOL_DIGITS);
   double tick = SymbolInfoDouble(sym,SYMBOL_TRADE_TICK_SIZE);
   double p = price;
   if(tick > 0.0)
      p = MathRound(price / tick) * tick;
   return(NormalizeDouble(p,dig));
  }

double CReversalBot::NormVolume(const string sym,double vol) const
  {
   double vmin  = SymbolInfoDouble(sym,SYMBOL_VOLUME_MIN);
   double vmax  = SymbolInfoDouble(sym,SYMBOL_VOLUME_MAX);
   double vstep = SymbolInfoDouble(sym,SYMBOL_VOLUME_STEP);
   if(vstep <= 0.0)
      vstep = 0.01;
   if(MaxLotCap > 0.0)
      vmax = MathMin(vmax,MaxLotCap);

   vol = MathFloor(vol / vstep + 0.5) * vstep;
   if(vol < vmin)
      vol = vmin;
   if(vol > vmax)
      vol = vmax;

   int prec = 2;
   if(vstep >= 0.1)
      prec = 1;
   else
      if(vstep < 0.01)
         prec = 3;
   return(NormalizeDouble(vol,prec));
  }

//+------------------------------------------------------------------+
bool CReversalBot::SpreadOK(const string sym) const
  {
   if(MaxSpreadPoints <= 0)
      return(true);
   double ask = SymbolInfoDouble(sym,SYMBOL_ASK);
   double bid = SymbolInfoDouble(sym,SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0)
      return(false);
   double pts = (ask - bid) / PointNorm(sym);
   return(pts <= (double)MaxSpreadPoints);
  }

//+------------------------------------------------------------------+
bool CReversalBot::SessionOK(const datetime t) const
  {
   MqlDateTime dt;
   TimeToStruct(t,dt);

   if(StringLen(TradeDays) > 0)
     {
      string want = IntegerToString(dt.day_of_week);
      if(StringFind(TradeDays,want) < 0)
         return(false);
     }

   if(StartHour == EndHour)
      return(true);                       // no hour restriction
   if(StartHour < EndHour)
      return(dt.hour >= StartHour && dt.hour < EndHour);
   return(dt.hour >= StartHour || dt.hour < EndHour);   // window wraps midnight
  }

//+------------------------------------------------------------------+
bool CReversalBot::NewBar(const int idx)
  {
   datetime t = iTime(m_syms[idx],Timeframe,0);
   if(t == 0)
      return(false);
   if(t == m_lastBar[idx])
      return(false);
   bool first = (m_lastBar[idx] == 0);
   m_lastBar[idx] = t;
   return(!first);                        // ignore the very first tick after attach
  }

//+------------------------------------------------------------------+
double CReversalBot::BaseLot(const string sym) const
  {
   double lot = BaseLotSize;
   if(LotMode == SFX_LOT_BALANCE && BalancePerLot > 0.0)
     {
      double bal = AccountInfoDouble(ACCOUNT_BALANCE);
      lot = BaseLotSize * (bal / BalancePerLot);
     }
   return(NormVolume(sym,lot));
  }

//+------------------------------------------------------------------+
//| Distance the market must have travelled for a fade to be valid    |
//+------------------------------------------------------------------+
double CReversalBot::TriggerDistance(const string sym,const int idx)
  {
   if(TriggerMode == SFX_TRIG_POINTS || m_atrHandle[idx] == INVALID_HANDLE)
      return(PtsToPrice(sym,MinMovePoints));

   double buf[];
   if(CopyBuffer(m_atrHandle[idx],0,1,1,buf) < 1)
      return(PtsToPrice(sym,MinMovePoints));
   return(buf[0] * AtrMult);
  }

//+------------------------------------------------------------------+
//| Fade signal: +1 buy the low, -1 sell the high, 0 nothing          |
//|                                                                   |
//| The published history shows first legs opening at the extreme of  |
//| the recent range after an adverse run: buys sit at the low of the |
//| preceding 6-12h window (median position 0.00 in the range),       |
//| sells at the high (median 1.00).                                  |
//+------------------------------------------------------------------+
int CReversalBot::FadeSignal(const string sym,const int idx)
  {
   int need = LookbackBars + 1;
   MqlRates r[];
   if(CopyRates(sym,Timeframe,1,need,r) < need)
      return(0);
   ArraySetAsSeries(r,true);          // r[0] = last closed bar

   double hi = r[0].high;
   double lo = r[0].low;
   for(int i=1; i<LookbackBars; i++)
     {
      hi = MathMax(hi,r[i].high);
      lo = MathMin(lo,r[i].low);
     }

   double close  = r[0].close;
   double anchor = r[LookbackBars-1].open;     // open of the oldest bar in the window
   double trig   = TriggerDistance(sym,idx);
   double tol    = PtsToPrice(sym,ExtremeTolerance);

   //--- market fell into the low of the window -> fade it long
   if((anchor - close) >= trig && close <= lo + tol)
      return(1);
   //--- market rallied into the high of the window -> fade it short
   if((close - anchor) >= trig && close >= hi - tol)
      return(-1);
   return(0);
  }

//+------------------------------------------------------------------+
//| Gather this bot's open positions on one symbol                    |
//+------------------------------------------------------------------+
bool CReversalBot::CollectBasket(const string sym,int &count,int &dir,double &totVol,
                                 double &breakEven,double &firstVol,double &firstPrice,
                                 double &worstPrice,double &profit)
  {
   count      = 0;
   dir        = 0;
   totVol     = 0.0;
   breakEven  = 0.0;
   firstVol   = 0.0;
   firstPrice = 0.0;
   worstPrice = 0.0;
   profit     = 0.0;

   double   weighted    = 0.0;
   datetime firstTime   = 0;
   ulong    firstTicket = 0;

   for(int i=PositionsTotal()-1; i>=0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != Magic)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != sym)
         continue;

      long   type = PositionGetInteger(POSITION_TYPE);
      double vol  = PositionGetDouble(POSITION_VOLUME);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      datetime tm = (datetime)PositionGetInteger(POSITION_TIME);
      int    d    = (type == POSITION_TYPE_BUY) ? 1 : -1;

      if(count == 0)
        {
         dir         = d;
         worstPrice  = open;
         firstTime   = tm;
         firstTicket = ticket;
         firstVol    = vol;
         firstPrice  = open;
        }
      else
        {
         if(d != dir)
            continue;                       // never mix directions inside one basket
         if(tm < firstTime || (tm == firstTime && ticket < firstTicket))
           {
            firstTime   = tm;
            firstTicket = ticket;
            firstVol    = vol;
            firstPrice  = open;
           }
         if((dir > 0 && open < worstPrice) || (dir < 0 && open > worstPrice))
            worstPrice = open;
        }

      count++;
      totVol   += vol;
      weighted += open * vol;
      profit   += PositionGetDouble(POSITION_PROFIT)
                  + PositionGetDouble(POSITION_SWAP);
     }

   if(count == 0)
      return(false);
   breakEven = weighted / totVol;
   return(true);
  }

//+------------------------------------------------------------------+
//| Money the basket must make: what leg #1 would have made at its TP |
//+------------------------------------------------------------------+
double CReversalBot::TargetMoney(const string sym,const double firstVol) const
  {
   double tickSize  = SymbolInfoDouble(sym,SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(sym,SYMBOL_TRADE_TICK_VALUE);
   if(tickSize <= 0.0 || tickValue <= 0.0)
      return(0.0);
   double dist = PtsToPrice(sym,TakeProfitPoints);
   return((dist / tickSize) * tickValue * firstVol);
  }

//+------------------------------------------------------------------+
//| Put one common TP (and optionally one common SL) on every leg     |
//|                                                                   |
//| target distance from break-even = TP * firstLot / totalLot, so    |
//| the whole basket banks the money the first leg was aiming at.     |
//+------------------------------------------------------------------+
void CReversalBot::SyncBasket(const string sym,const int dir,const double totVol,
                              const double breakEven,const double firstVol,const double firstPrice)
  {
   if(totVol <= 0.0)
      return;

   double dist   = PtsToPrice(sym,TakeProfitPoints) * (firstVol / totVol);
   double tpWant = NormPrice(sym,breakEven + dir * dist);
   double slWant = 0.0;
   if(StopLossPoints > 0 && CommonStopLoss)
      slWant = NormPrice(sym,firstPrice - dir * PtsToPrice(sym,StopLossPoints));

   //--- respect the broker's minimum distance from the market
   int    stopLevel = (int)SymbolInfoInteger(sym,SYMBOL_TRADE_STOPS_LEVEL);
   double minDist   = stopLevel * SymbolInfoDouble(sym,SYMBOL_POINT);
   double bid       = SymbolInfoDouble(sym,SYMBOL_BID);
   double ask       = SymbolInfoDouble(sym,SYMBOL_ASK);
   double ref       = (dir > 0) ? bid : ask;
   if(minDist > 0.0)
     {
      if(dir > 0 && tpWant < ref + minDist)
         tpWant = NormPrice(sym,ref + minDist);
      if(dir < 0 && tpWant > ref - minDist)
         tpWant = NormPrice(sym,ref - minDist);
     }

   double tol = PointNorm(sym) * 0.5;

   for(int i=PositionsTotal()-1; i>=0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != Magic)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != sym)
         continue;

      double curTP = PositionGetDouble(POSITION_TP);
      double curSL = PositionGetDouble(POSITION_SL);
      double newSL = curSL;

      if(StopLossPoints > 0)
        {
         if(CommonStopLoss)
            newSL = slWant;
         else
           {
            double open = PositionGetDouble(POSITION_PRICE_OPEN);
            newSL = NormPrice(sym,open - dir * PtsToPrice(sym,StopLossPoints));
           }
        }

      bool needTP = (MathAbs(curTP - tpWant) > tol);
      bool needSL = (StopLossPoints > 0 && MathAbs(curSL - newSL) > tol);
      if(needTP || needSL)
         m_trade.PositionModify(ticket,newSL,tpWant);
     }
  }

//+------------------------------------------------------------------+
void CReversalBot::CloseBasket(const string sym)
  {
   for(int i=PositionsTotal()-1; i>=0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != Magic)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != sym)
         continue;
      m_trade.PositionClose(ticket,Slippage);
     }
  }

//+------------------------------------------------------------------+
void CReversalBot::AddLeg(const string sym,const int dir,const double vol)
  {
   if(!SpreadOK(sym))
      return;
   double price = (dir > 0) ? SymbolInfoDouble(sym,SYMBOL_ASK)
                  : SymbolInfoDouble(sym,SYMBOL_BID);
   double sl = 0.0;
   if(StopLossPoints > 0 && !CommonStopLoss)
      sl = NormPrice(sym,price - dir * PtsToPrice(sym,StopLossPoints));

   bool ok = (dir > 0)
             ? m_trade.Buy(vol,sym,0.0,sl,0.0,m_name)
             : m_trade.Sell(vol,sym,0.0,sl,0.0,m_name);
   if(!ok)
      PrintFormat("%s: %s add-leg failed, retcode %d (%s)",
                  m_name,sym,m_trade.ResultRetcode(),m_trade.ResultRetcodeDescription());
  }

//+------------------------------------------------------------------+
void CReversalBot::OpenFirstLeg(const string sym,const int dir)
  {
   if(!SpreadOK(sym))
      return;
   double vol   = BaseLot(sym);
   double price = (dir > 0) ? SymbolInfoDouble(sym,SYMBOL_ASK)
                  : SymbolInfoDouble(sym,SYMBOL_BID);
   double sl = 0.0, tp = 0.0;
   if(StopLossPoints > 0)
      sl = NormPrice(sym,price - dir * PtsToPrice(sym,StopLossPoints));
   if(TakeProfitPoints > 0)
      tp = NormPrice(sym,price + dir * PtsToPrice(sym,TakeProfitPoints));

   bool ok = (dir > 0)
             ? m_trade.Buy(vol,sym,0.0,sl,tp,m_name)
             : m_trade.Sell(vol,sym,0.0,sl,tp,m_name);
   if(!ok)
      PrintFormat("%s: %s entry failed, retcode %d (%s)",
                  m_name,sym,m_trade.ResultRetcode(),m_trade.ResultRetcodeDescription());
  }

//+------------------------------------------------------------------+
int CReversalBot::CountPendings(const string sym) const
  {
   int n = 0;
   for(int i=OrdersTotal()-1; i>=0; i--)
     {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      if(OrderGetInteger(ORDER_MAGIC) != Magic)
         continue;
      if(OrderGetString(ORDER_SYMBOL) != sym)
         continue;
      n++;
     }
   return(n);
  }

//+------------------------------------------------------------------+
//| Mean-reversion straddle: a Buy Limit under the market and a Sell  |
//| Limit above it, both carrying the wide protective stop.           |
//+------------------------------------------------------------------+
void CReversalBot::PlaceStraddle(const string sym,const int idx)
  {
   double bid = SymbolInfoDouble(sym,SYMBOL_BID);
   double ask = SymbolInfoDouble(sym,SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0)
      return;

   double ref = (bid + ask) / 2.0;
   double d   = (TriggerMode == SFX_TRIG_ATR)
                ? TriggerDistance(sym,idx) : PtsToPrice(sym,StraddleDistance);
   if(d <= 0.0)
      return;

   double vol     = BaseLot(sym);
   double buyPx   = NormPrice(sym,ref - d);
   double sellPx  = NormPrice(sym,ref + d);
   double buySL   = (StopLossPoints > 0) ? NormPrice(sym,buyPx  - PtsToPrice(sym,StopLossPoints)) : 0.0;
   double sellSL  = (StopLossPoints > 0) ? NormPrice(sym,sellPx + PtsToPrice(sym,StopLossPoints)) : 0.0;

   bool okB = m_trade.BuyLimit(vol,buyPx,sym,buySL,0.0,ORDER_TIME_GTC,0,m_name);
   bool okS = m_trade.SellLimit(vol,sellPx,sym,sellSL,0.0,ORDER_TIME_GTC,0,m_name);
   if(okB || okS)
      m_straddleAt[idx] = TimeCurrent();
   if(!okB || !okS)
      PrintFormat("%s: %s straddle partially placed (buy=%s sell=%s) retcode %d",
                  m_name,sym,(string)okB,(string)okS,m_trade.ResultRetcode());
  }

//+------------------------------------------------------------------+
void CReversalBot::ExpirePendings(const string sym,const int idx)
  {
   if(m_straddleAt[idx] == 0 || StraddleExpiryHours <= 0.0)
      return;
   double age = (double)(TimeCurrent() - m_straddleAt[idx]) / 3600.0;
   if(age < StraddleExpiryHours)
      return;

   for(int i=OrdersTotal()-1; i>=0; i--)
     {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      if(OrderGetInteger(ORDER_MAGIC) != Magic)
         continue;
      if(OrderGetString(ORDER_SYMBOL) != sym)
         continue;
      m_trade.OrderDelete(ticket);
     }
   m_straddleAt[idx] = 0;
  }

//+------------------------------------------------------------------+
//| Main per-tick routine                                             |
//+------------------------------------------------------------------+
void CReversalBot::Process(void)
  {
   if(!Enabled || !m_ready)
      return;

   for(int idx=0; idx<ArraySize(m_syms); idx++)
     {
      string sym = m_syms[idx];
      bool   bar = NewBar(idx);

      //--- unfilled straddle legs expire on schedule, filled or not
      ExpirePendings(sym,idx);

      int    count, dir;
      double totVol, breakEven, firstVol, firstPrice, worstPrice, profit;
      bool   hasBasket = CollectBasket(sym,count,dir,totVol,breakEven,
                                       firstVol,firstPrice,worstPrice,profit);

      //--- 1. an open basket is managed first
      if(hasBasket)
        {
         //--- a filled straddle must not leave the opposite limit live:
         //    two opposite baskets on one symbol cannot both be managed.
         if(EntryMode == SFX_ENTRY_STRADDLE && CountPendings(sym) > 0)
            for(int j=OrdersTotal()-1; j>=0; j--)
              {
               ulong t = OrderGetTicket(j);
               if(t == 0)
                  continue;
               if(OrderGetInteger(ORDER_MAGIC) == Magic && OrderGetString(ORDER_SYMBOL) == sym)
                  m_trade.OrderDelete(t);
              }

         SyncBasket(sym,dir,totVol,breakEven,firstVol,firstPrice);

         //--- hard money backstop: this is what bounds a bad basket, not the
         //--- price stop. It is checked before the profit target so that a
         //--- basket in trouble is cut on the same tick it crosses the limit.
         if(MaxBasketLossPct > 0.0)
           {
            double limit = -MaxBasketLossPct / 100.0 * AccountInfoDouble(ACCOUNT_BALANCE);
            if(profit <= limit)
              {
               PrintFormat("%s: %s basket cut at %.2f (limit %.2f, %d legs)",
                           m_name,sym,profit,limit,count);
               CloseBasket(sym);
               continue;
              }
           }

         if(UseMoneyClose)
           {
            double target = TargetMoney(sym,firstVol);
            if(target > 0.0 && profit >= target)
              {
               CloseBasket(sym);
               continue;
              }
           }

         bool volRoom = (MaxBasketLots <= 0.0 || totVol < MaxBasketLots);
         if(count < MaxLegs && volRoom && LotMultiplier > 0.0 && GridStepPoints > 0)
           {
            double factor = MathPow(GridStepFactor,MathMax(0,count-1));
            double step   = PtsToPrice(sym,GridStepPoints) * factor;
            double px     = (dir > 0) ? SymbolInfoDouble(sym,SYMBOL_ASK)
                            : SymbolInfoDouble(sym,SYMBOL_BID);
            double adverse = (dir > 0) ? (worstPrice - px) : (px - worstPrice);
            if(adverse >= step)
              {
               double nextVol = NormVolume(sym,BaseLot(sym) * MathPow(LotMultiplier,count));
               AddLeg(sym,dir,nextVol);
              }
           }
         continue;                          // never look for a new entry while loaded
        }

      //--- 2. flat: look for a new first leg
      if(EntryMode == SFX_ENTRY_STRADDLE)
        {
         if(!bar)
            continue;
         MqlDateTime dt;
         TimeToStruct(TimeCurrent(),dt);
         datetime day = (datetime)(TimeCurrent() / 86400);
         if(dt.hour == StraddleHour && m_straddleDay[idx] != day
            && CountPendings(sym) == 0 && SessionOK(TimeCurrent()))
           {
            m_straddleDay[idx] = day;
            PlaceStraddle(sym,idx);
           }
         continue;
        }

      if(!bar)
         continue;
      if(!SessionOK(TimeCurrent()))
         continue;
      int sig = FadeSignal(sym,idx);
      if(sig == 0)
         continue;
      //--- do not let a second bot pile into a direction another one already holds
      if(MaxSameDirBaskets > 0 && SFXCountDirBaskets(sym,sig) >= MaxSameDirBaskets)
         continue;
      OpenFirstLeg(sym,sig);
     }
  }
//+------------------------------------------------------------------+
