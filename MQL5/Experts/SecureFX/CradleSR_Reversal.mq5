//+------------------------------------------------------------------+
//|                                          CradleSR_Reversal.mq5   |
//|                                                                   |
//|  Reconstruction of the multi-bot reversal system published as     |
//|  MQL5 signal #1750952 ("Cradle ... SecureFX Trader").             |
//|                                                                   |
//|  The vendor describes it as: "Custom bots scanning for strong     |
//|  reversal movements on AUDCAD and NZDCAD. 4 bots used to pick     |
//|  these movements and trade independent to each other."            |
//|                                                                   |
//|  This EA runs four independent CReversalBot instances, each with  |
//|  its own magic number, symbol list, signal settings and basket.   |
//|  Default parameters are the values measured from the published    |
//|  trade history - see docs/REVERSE_ENGINEERING.md for the full     |
//|  derivation of every number below.                                |
//|                                                                   |
//|  Attach to ONE chart only. The bots address their symbols         |
//|  directly, so the chart symbol/period are irrelevant.             |
//+------------------------------------------------------------------+
#property copyright "Reverse-engineering study"
#property link      "https://www.mql5.com/en/signals/1750952"
#property version   "1.10"
#property description "Four independent AUDCAD/NZDCAD reversal bots with averaging recovery."
#property description "Reconstructed from published trade history - test on demo first."

#include <SecureFX\ReversalBot.mqh>

//--- shared ---------------------------------------------------------
input group "=== Global ==="
input ulong  InpSlippage        = 30;      // Max slippage (points)
input int    InpMaxSpread       = 60;      // Max spread (5-digit points, 0 = off)
input bool   InpShowPanel       = true;    // Show status comment on chart

input group "=== Risk backstops (these bound the damage, not the price stop) ==="
input double InpMaxBasketLossPct = 6.0;    // Cut ONE basket at this % of balance lost (0 = off)
input double InpMaxPortfolioLoss = 12.0;   // Flatten ALL baskets at this combined % lost (0 = off)
input double InpMaxBasketLots    = 0.0;    // Stop adding legs above this total volume (0 = off)
input int    InpMaxSameDirBaskets= 1;      // Bots allowed to hold one direction on one symbol
input double InpEquityStopPct    = 0.0;    // Flatten and HALT below this % of balance (0 = off)

//--- bot 1 ----------------------------------------------------------
input group "=== Bot 1 : core H1 fade ==="
input bool            B1_Enabled      = true;                // Enabled
input long            B1_Magic        = 17509521;            // Magic number
input string          B1_Symbols      = "AUDCAD,NZDCAD,AUDNZD";     // Symbols (comma separated)
input ENUM_TIMEFRAMES B1_Timeframe    = PERIOD_H1;           // Signal timeframe
input int             B1_Lookback     = 8;                  // Range lookback (bars)
input ENUM_SFX_TRIGGER B1_TriggerMode = SFX_TRIG_POINTS;     // Trigger measurement
input int             B1_MinMove      = 120;                 // Min adverse move (points)
input double          B1_AtrMult      = 1.0;                 // ATR multiple (ATR mode)
input int             B1_Tolerance    = 40;                  // Distance allowed from range extreme
input int             B1_StartHour    = 0;                   // Session start hour (server)
input int             B1_EndHour      = 24;                   // Session end hour (server)
input string          B1_Days         = "12345";             // Trading days (1=Mon .. 5=Fri)
input int             B1_TakeProfit   = 299;                 // Take profit (points)
input int             B1_StopLoss     = 0;                   // Broker stop (points, 0 = none)
input int             B1_GridStep     = 200;                 // Grid step (points)
input double          B1_GridFactor   = 1.0;                 // Grid step growth per leg
input double          B1_LotMult      = 1.5;                 // Lot multiplier per leg
input int             B1_MaxLegs      = 6;                  // Max legs per basket
input ENUM_SFX_LOT    B1_LotMode      = SFX_LOT_FIXED;       // Lot mode
input double          B1_BaseLot      = 0.01;                // Base lot
input double          B1_BalPerLot    = 15000;               // Balance per base lot (balance mode)

//--- bot 2 ----------------------------------------------------------
input group "=== Bot 2 : wide-target fade ==="
input bool            B2_Enabled      = true;                // Enabled
input long            B2_Magic        = 17509522;            // Magic number
input string          B2_Symbols      = "NZDCAD";            // Symbols (comma separated)
input ENUM_TIMEFRAMES B2_Timeframe    = PERIOD_H1;           // Signal timeframe
input int             B2_Lookback     = 8;                  // Range lookback (bars)
input ENUM_SFX_TRIGGER B2_TriggerMode = SFX_TRIG_POINTS;     // Trigger measurement
input int             B2_MinMove      = 120;                 // Min adverse move (points)
input double          B2_AtrMult      = 1.2;                 // ATR multiple (ATR mode)
input int             B2_Tolerance    = 40;                  // Distance allowed from range extreme
input int             B2_StartHour    = 0;                   // Session start hour (server)
input int             B2_EndHour      = 24;                  // Session end hour (server)
input string          B2_Days         = "12345";             // Trading days (1=Mon .. 5=Fri)
input int             B2_TakeProfit   = 425;                 // Take profit (points)
input int             B2_StopLoss     = 0;                   // Broker stop (points, 0 = none)
input int             B2_GridStep     = 200;                 // Grid step (points)
input double          B2_GridFactor   = 1.0;                 // Grid step growth per leg
input double          B2_LotMult      = 1.5;                 // Lot multiplier per leg
input int             B2_MaxLegs      = 6;                  // Max legs per basket
input ENUM_SFX_LOT    B2_LotMode      = SFX_LOT_FIXED;       // Lot mode
input double          B2_BaseLot      = 0.01;                // Base lot
input double          B2_BalPerLot    = 15000;               // Balance per base lot (balance mode)

//--- bot 3 ----------------------------------------------------------
input group "=== Bot 3 : fast-target fade ==="
input bool            B3_Enabled      = true;                // Enabled
input long            B3_Magic        = 17509523;            // Magic number
input string          B3_Symbols      = "AUDNZD";            // Symbols (comma separated)
input ENUM_TIMEFRAMES B3_Timeframe    = PERIOD_H1;           // Signal timeframe
input int             B3_Lookback     = 8;                   // Range lookback (bars)
input ENUM_SFX_TRIGGER B3_TriggerMode = SFX_TRIG_POINTS;     // Trigger measurement
input int             B3_MinMove      = 120;                 // Min adverse move (points)
input double          B3_AtrMult      = 0.8;                 // ATR multiple (ATR mode)
input int             B3_Tolerance    = 40;                  // Distance allowed from range extreme
input int             B3_StartHour    = 0;                   // Session start hour (server)
input int             B3_EndHour      = 24;                  // Session end hour (server)
input string          B3_Days         = "12345";             // Trading days (1=Mon .. 5=Fri)
input int             B3_TakeProfit   = 207;                 // Take profit (points)
input int             B3_StopLoss     = 0;                   // Broker stop (points, 0 = none)
input int             B3_GridStep     = 200;                 // Grid step (points)
input double          B3_GridFactor   = 1.0;                 // Grid step growth per leg
input double          B3_LotMult      = 1.5;                 // Lot multiplier per leg
input int             B3_MaxLegs      = 6;                   // Max legs per basket
input ENUM_SFX_LOT    B3_LotMode      = SFX_LOT_FIXED;       // Lot mode
input double          B3_BaseLot      = 0.01;                // Base lot
input double          B3_BalPerLot    = 15000;               // Balance per base lot (balance mode)

//--- bot 4 ----------------------------------------------------------
input group "=== Bot 4 : limit straddle ==="
input bool            B4_Enabled      = true;                // Enabled
input long            B4_Magic        = 17509524;            // Magic number
input string          B4_Symbols      = "AUDCAD,NZDCAD,AUDNZD";     // Symbols (comma separated)
input ENUM_TIMEFRAMES B4_Timeframe    = PERIOD_H1;           // Scheduling timeframe
input int             B4_StraddleHour = 17;                  // Hour the straddle is placed (server)
input int             B4_Distance     = 350;                 // Distance either side (points)
input double          B4_ExpiryHours  = 5.0;                 // Delete unfilled orders after (hours)
input ENUM_SFX_TRIGGER B4_TriggerMode = SFX_TRIG_POINTS;     // Distance measurement
input double          B4_AtrMult      = 1.0;                 // ATR multiple (ATR mode)
input string          B4_Days         = "12345";             // Trading days (1=Mon .. 5=Fri)
input int             B4_TakeProfit   = 345;                 // Take profit (points)
input int             B4_StopLoss     = 0;                   // Broker stop (points, 0 = none)
input int             B4_GridStep     = 200;                 // Grid step (points)
input double          B4_GridFactor   = 1.0;                 // Grid step growth per leg
input double          B4_LotMult      = 1.5;                 // Lot multiplier per leg
input int             B4_MaxLegs      = 6;                   // Max legs per basket
input ENUM_SFX_LOT    B4_LotMode      = SFX_LOT_FIXED;       // Lot mode
input double          B4_BaseLot      = 0.01;                // Base lot
input double          B4_BalPerLot    = 15000;               // Balance per base lot (balance mode)

//--- runtime --------------------------------------------------------
CReversalBot  Bot1, Bot2, Bot3, Bot4;
bool          g_halted = false;

//+------------------------------------------------------------------+
int OnInit(void)
  {
   //--- bot 1
   Bot1.Enabled          = B1_Enabled;
   Bot1.Magic            = B1_Magic;
   Bot1.Symbols          = B1_Symbols;
   Bot1.Timeframe        = B1_Timeframe;
   Bot1.EntryMode        = SFX_ENTRY_MARKET;
   Bot1.LookbackBars     = B1_Lookback;
   Bot1.TriggerMode      = B1_TriggerMode;
   Bot1.MinMovePoints    = B1_MinMove;
   Bot1.AtrMult          = B1_AtrMult;
   Bot1.ExtremeTolerance = B1_Tolerance;
   Bot1.StartHour        = B1_StartHour;
   Bot1.EndHour          = B1_EndHour;
   Bot1.TradeDays        = B1_Days;
   Bot1.TakeProfitPoints = B1_TakeProfit;
   Bot1.StopLossPoints   = B1_StopLoss;
   Bot1.GridStepPoints   = B1_GridStep;
   Bot1.GridStepFactor  = B1_GridFactor;
   Bot1.LotMultiplier    = B1_LotMult;
   Bot1.MaxLegs          = B1_MaxLegs;
   Bot1.LotMode          = B1_LotMode;
   Bot1.BaseLotSize      = B1_BaseLot;
   Bot1.BalancePerLot    = B1_BalPerLot;
   Bot1.MaxBasketLossPct = InpMaxBasketLossPct;
   Bot1.MaxBasketLots    = InpMaxBasketLots;
   Bot1.MaxSameDirBaskets= InpMaxSameDirBaskets;
   Bot1.MaxSpreadPoints  = InpMaxSpread;
   Bot1.Slippage         = InpSlippage;

   //--- bot 2
   Bot2.Enabled          = B2_Enabled;
   Bot2.Magic            = B2_Magic;
   Bot2.Symbols          = B2_Symbols;
   Bot2.Timeframe        = B2_Timeframe;
   Bot2.EntryMode        = SFX_ENTRY_MARKET;
   Bot2.LookbackBars     = B2_Lookback;
   Bot2.TriggerMode      = B2_TriggerMode;
   Bot2.MinMovePoints    = B2_MinMove;
   Bot2.AtrMult          = B2_AtrMult;
   Bot2.ExtremeTolerance = B2_Tolerance;
   Bot2.StartHour        = B2_StartHour;
   Bot2.EndHour          = B2_EndHour;
   Bot2.TradeDays        = B2_Days;
   Bot2.TakeProfitPoints = B2_TakeProfit;
   Bot2.StopLossPoints   = B2_StopLoss;
   Bot2.GridStepPoints   = B2_GridStep;
   Bot2.GridStepFactor  = B2_GridFactor;
   Bot2.LotMultiplier    = B2_LotMult;
   Bot2.MaxLegs          = B2_MaxLegs;
   Bot2.LotMode          = B2_LotMode;
   Bot2.BaseLotSize      = B2_BaseLot;
   Bot2.BalancePerLot    = B2_BalPerLot;
   Bot2.MaxBasketLossPct = InpMaxBasketLossPct;
   Bot2.MaxBasketLots    = InpMaxBasketLots;
   Bot2.MaxSameDirBaskets= InpMaxSameDirBaskets;
   Bot2.MaxSpreadPoints  = InpMaxSpread;
   Bot2.Slippage         = InpSlippage;

   //--- bot 3
   Bot3.Enabled          = B3_Enabled;
   Bot3.Magic            = B3_Magic;
   Bot3.Symbols          = B3_Symbols;
   Bot3.Timeframe        = B3_Timeframe;
   Bot3.EntryMode        = SFX_ENTRY_MARKET;
   Bot3.LookbackBars     = B3_Lookback;
   Bot3.TriggerMode      = B3_TriggerMode;
   Bot3.MinMovePoints    = B3_MinMove;
   Bot3.AtrMult          = B3_AtrMult;
   Bot3.ExtremeTolerance = B3_Tolerance;
   Bot3.StartHour        = B3_StartHour;
   Bot3.EndHour          = B3_EndHour;
   Bot3.TradeDays        = B3_Days;
   Bot3.TakeProfitPoints = B3_TakeProfit;
   Bot3.StopLossPoints   = B3_StopLoss;
   Bot3.GridStepPoints   = B3_GridStep;
   Bot3.GridStepFactor  = B3_GridFactor;
   Bot3.LotMultiplier    = B3_LotMult;
   Bot3.MaxLegs          = B3_MaxLegs;
   Bot3.LotMode          = B3_LotMode;
   Bot3.BaseLotSize      = B3_BaseLot;
   Bot3.BalancePerLot    = B3_BalPerLot;
   Bot3.MaxBasketLossPct = InpMaxBasketLossPct;
   Bot3.MaxBasketLots    = InpMaxBasketLots;
   Bot3.MaxSameDirBaskets= InpMaxSameDirBaskets;
   Bot3.MaxSpreadPoints  = InpMaxSpread;
   Bot3.Slippage         = InpSlippage;

   //--- bot 4
   Bot4.Enabled            = B4_Enabled;
   Bot4.Magic              = B4_Magic;
   Bot4.Symbols            = B4_Symbols;
   Bot4.Timeframe          = B4_Timeframe;
   Bot4.EntryMode          = SFX_ENTRY_STRADDLE;
   Bot4.StraddleHour       = B4_StraddleHour;
   Bot4.StraddleDistance   = B4_Distance;
   Bot4.StraddleExpiryHours= B4_ExpiryHours;
   Bot4.TriggerMode        = B4_TriggerMode;
   Bot4.AtrMult            = B4_AtrMult;
   Bot4.TradeDays          = B4_Days;
   Bot4.StartHour          = 0;
   Bot4.EndHour            = 24;
   Bot4.TakeProfitPoints   = B4_TakeProfit;
   Bot4.StopLossPoints     = B4_StopLoss;
   Bot4.GridStepPoints     = B4_GridStep;
   Bot4.GridStepFactor  = B4_GridFactor;
   Bot4.LotMultiplier      = B4_LotMult;
   Bot4.MaxLegs            = B4_MaxLegs;
   Bot4.LotMode            = B4_LotMode;
   Bot4.BaseLotSize        = B4_BaseLot;
   Bot4.BalancePerLot      = B4_BalPerLot;
   Bot4.MaxBasketLossPct  = InpMaxBasketLossPct;
   Bot4.MaxBasketLots     = InpMaxBasketLots;
   Bot4.MaxSameDirBaskets = InpMaxSameDirBaskets;
   Bot4.MaxSpreadPoints    = InpMaxSpread;
   Bot4.Slippage           = InpSlippage;

   if(!Bot1.Init("Bot1-core"))     return(INIT_FAILED);
   if(!Bot2.Init("Bot2-wide"))     return(INIT_FAILED);
   if(!Bot3.Init("Bot3-fast"))     return(INIT_FAILED);
   if(!Bot4.Init("Bot4-straddle")) return(INIT_FAILED);

   //--- the bots trade symbols other than the chart symbol, whose ticks do not
   //--- call OnTick here; the timer guarantees they are serviced regardless.
   EventSetTimer(1);
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   Bot1.Deinit();
   Bot2.Deinit();
   Bot3.Deinit();
   Bot4.Deinit();
   Comment("");
  }

//+------------------------------------------------------------------+
//| Optional account-level circuit breaker                            |
//+------------------------------------------------------------------+
bool EquityStopHit(void)
  {
   if(InpEquityStopPct <= 0.0)
      return(false);
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
   if(bal <= 0.0)
      return(false);
   return((eq / bal) * 100.0 < InpEquityStopPct);
  }

//+------------------------------------------------------------------+
void CloseEverything(void)
  {
   CTrade t;
   long magics[4];
   magics[0] = B1_Magic;
   magics[1] = B2_Magic;
   magics[2] = B3_Magic;
   magics[3] = B4_Magic;

   for(int i=PositionsTotal()-1; i>=0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long m = PositionGetInteger(POSITION_MAGIC);
      for(int k=0; k<4; k++)
         if(m == magics[k])
           {
            t.SetExpertMagicNumber(m);
            t.PositionClose(ticket,InpSlippage);
            break;
           }
     }
   for(int i=OrdersTotal()-1; i>=0; i--)
     {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0)
         continue;
      long m = OrderGetInteger(ORDER_MAGIC);
      for(int k=0; k<4; k++)
         if(m == magics[k])
           {
            t.OrderDelete(ticket);
            break;
           }
     }
  }

//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
//| Combined floating P/L of every basket this EA owns                |
//+------------------------------------------------------------------+
double PortfolioFloating(void)
  {
   double p = 0.0;
   for(int i=PositionsTotal()-1; i>=0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(!SFXIsOurMagic(PositionGetInteger(POSITION_MAGIC)))
         continue;
      p += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   return(p);
  }

//+------------------------------------------------------------------+
void RunBots(void)
  {
   if(g_halted)
      return;

   //--- portfolio backstop. Several bots can be underwater at once, so a
   //--- per-basket limit alone does not bound the account. This does.
   if(InpMaxPortfolioLoss > 0.0)
     {
      double lim = -InpMaxPortfolioLoss / 100.0 * AccountInfoDouble(ACCOUNT_BALANCE);
      double fl  = PortfolioFloating();
      if(fl <= lim)
        {
         PrintFormat("Portfolio backstop: floating %.2f <= %.2f, flattening all baskets.",fl,lim);
         CloseEverything();
         return;
        }
     }

   if(EquityStopHit())
     {
      Print("Equity stop triggered - flattening all bots.");
      CloseEverything();
      g_halted = true;
      return;
     }

   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) ||
      !MQLInfoInteger(MQL_TRADE_ALLOWED)           ||
      !AccountInfoInteger(ACCOUNT_TRADE_EXPERT))
      return;

   Bot1.Process();
   Bot2.Process();
   Bot3.Process();
   Bot4.Process();
  }

//+------------------------------------------------------------------+
void OnTick(void)
  {
   RunBots();
  }

//+------------------------------------------------------------------+
void DrawPanel(void)
  {
   long   magics[4];
   string names[4]  = {"Bot1-core","Bot2-wide","Bot3-fast","Bot4-straddle"};
   int    legs[4]   = {0,0,0,0};
   double pnl[4]    = {0.0,0.0,0.0,0.0};
   magics[0] = B1_Magic;
   magics[1] = B2_Magic;
   magics[2] = B3_Magic;
   magics[3] = B4_Magic;

   for(int i=PositionsTotal()-1; i>=0; i--)
     {
      if(PositionGetTicket(i) == 0)
         continue;
      long m = PositionGetInteger(POSITION_MAGIC);
      for(int k=0; k<4; k++)
         if(m == magics[k])
           {
            legs[k]++;
            pnl[k] += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
           }
     }

   string s = "CradleSR Reversal (reconstruction)\n";
   s += "-------------------------------------\n";
   for(int k=0; k<4; k++)
      s += StringFormat("%-14s legs %2d   P/L %9.2f\n",names[k],legs[k],pnl[k]);
   s += StringFormat("Balance %.2f  Equity %.2f%s\n",
                     AccountInfoDouble(ACCOUNT_BALANCE),
                     AccountInfoDouble(ACCOUNT_EQUITY),
                     g_halted ? "   [HALTED]" : "");
   Comment(s);
  }

//+------------------------------------------------------------------+
//| The timer drives the bots too: symbols other than the chart       |
//| symbol would otherwise only be serviced when the chart ticks.     |
//+------------------------------------------------------------------+
void OnTimer(void)
  {
   static int beat = 0;
   RunBots();
   if(InpShowPanel && (++beat % 5) == 0)
      DrawPanel();
  }
//+------------------------------------------------------------------+
