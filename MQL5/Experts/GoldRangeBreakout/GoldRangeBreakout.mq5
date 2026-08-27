//+------------------------------------------------------------------+
//|                                           GoldRangeBreakout.mq5 |
//|                                                                  |
//| Range/breakout Expert Advisor for gold (XAUUSD).                 |
//|                                                                  |
//| It measures a reference range (a fixed session window or the last |
//| N bars), waits for a confirmed break of that range, then enters   |
//| with a fixed lot, an SL and a TP, and manages the trade with      |
//| breakeven, trailing stop and an optional partial close.           |
//|                                                                  |
//| Trade at your own risk. Always validate in the Strategy Tester    |
//| and on a demo account before going live.                          |
//+------------------------------------------------------------------+
#property copyright "GoldRangeBreakout"
#property version   "1.00"
#property description "Range breakout EA for XAUUSD with breakeven and trailing stop"
#property strict

#include <GoldRangeBreakout/Config.mqh>
#include <GoldRangeBreakout/RangeDetector.mqh>
#include <GoldRangeBreakout/MarketFilters.mqh>
#include <GoldRangeBreakout/RiskManager.mqh>
#include <GoldRangeBreakout/TradeExecutor.mqh>
#include <GoldRangeBreakout/PositionManager.mqh>

//+------------------------------------------------------------------+
//| Inputs                                                            |
//+------------------------------------------------------------------+
input group "=== General ==="
input long              InpMagicNumber        = 20250827;   // Magic number (unique per chart)
input string            InpTradeComment       = "GoldRange"; // Order comment
input ENUM_TIMEFRAMES   InpTimeframe          = PERIOD_M15; // Working timeframe
input ulong             InpDeviationPoints    = 30;         // Max slippage (points)
input bool              InpVerboseLog         = true;       // Log skipped setups
input bool              InpShowPanel          = true;       // Draw the on-chart panel

input group "=== Range detection ==="
input ENUM_RANGE_SOURCE InpRangeSource        = RANGE_SESSION;      // How the range is built
input int               InpSessionStartHour   = 0;    // Session start hour (server time)
input int               InpSessionStartMinute = 0;    // Session start minute
input int               InpSessionEndHour     = 7;    // Session end hour (server time)
input int               InpSessionEndMinute   = 0;    // Session end minute
input int               InpConsolidationBars  = 20;   // Bars measured (consolidation mode)
input double            InpMinRangePoints     = 800;  // Min range width (points, 0 = off)
input double            InpMaxRangePoints     = 6000; // Max range width (points, 0 = off)
input double            InpMaxRangeAtr        = 3.0;  // Max range width as ATR multiple (0 = off)

input group "=== Entries ==="
input ENUM_ENTRY_MODE   InpEntryMode          = ENTRY_BREAKOUT; // Breakout or mean reversion
input double            InpBreakoutBufferPts  = 100;  // Break must exceed the range by (points)
input bool              InpRequireCloseBeyond = true; // Confirm with a bar close beyond the level
input bool              InpAllowLongs         = true; // Allow buys
input bool              InpAllowShorts        = true; // Allow sells
input bool              InpOneTradePerSide    = true; // Only one trade per side, per range
input bool              InpResetRangeDaily    = true; // Rearm the setup every day

input group "=== Position sizing ==="
input double            InpLots               = 0.01; // Fixed lot size
input int               InpMaxPositions       = 1;    // Max concurrent positions
input int               InpMaxTradesPerDay    = 4;    // Max trades per day (0 = unlimited)

input group "=== Stop loss / take profit ==="
input ENUM_SL_MODE      InpSlMode             = SL_ATR;   // Stop loss mode
input double            InpSlRangeBufferPts   = 100;      // SL buffer beyond the range (points)
input double            InpSlAtrMultiplier    = 1.5;      // SL as ATR multiple
input double            InpSlFixedPoints      = 1500;     // Fixed SL (points)
input double            InpSlMinPoints        = 500;      // Minimum SL distance (points)
input ENUM_TP_MODE      InpTpMode             = TP_RISK_REWARD; // Take profit mode
input double            InpTpRangeMultiplier  = 1.0;      // TP as range-width multiple
input double            InpTpRiskReward       = 2.0;      // TP as multiple of the SL distance
input double            InpTpAtrMultiplier    = 3.0;      // TP as ATR multiple
input double            InpTpFixedPoints      = 3000;     // Fixed TP (points)

input group "=== Trade management ==="
input bool              InpUseBreakeven       = true; // Move SL to breakeven
input double            InpBreakevenTriggerPts= 800;  // Profit needed to arm breakeven (points)
input double            InpBreakevenLockPts   = 100;  // Points locked beyond entry
input bool              InpUseTrailing        = true; // Trailing stop
input double            InpTrailStartPts      = 1200; // Profit needed to start trailing (points)
input double            InpTrailDistancePts   = 700;  // Trailing distance (points)
input double            InpTrailStepPts       = 100;  // Minimum trailing step (points)
input bool              InpUsePartialClose    = false;// Partial close (needs volume > 1 lot step)
input double            InpPartialTriggerPts  = 1000; // Profit needed for the partial (points)
input double            InpPartialPercent     = 50.0; // Percent of the volume closed

input group "=== Filters ==="
input double            InpMaxSpreadPoints    = 350;  // Max spread (points, 0 = off)
input int               InpAtrPeriod          = 14;   // ATR period
input double            InpMinAtrPoints       = 300;  // Min ATR (points, 0 = off)
input double            InpMaxAtrPoints       = 0;    // Max ATR (points, 0 = off)
input bool              InpUseTradeWindow     = true; // Restrict entries to a time window
input int               InpTradeStartHour     = 7;    // Entry window start hour (server time)
input int               InpTradeEndHour       = 20;   // Entry window end hour (server time)
input bool              InpTradeMonday        = true; // Trade Monday
input bool              InpTradeTuesday       = true; // Trade Tuesday
input bool              InpTradeWednesday     = true; // Trade Wednesday
input bool              InpTradeThursday      = true; // Trade Thursday
input bool              InpTradeFriday        = true; // Trade Friday
input int               InpCloseAllHour       = -1;   // Flat-by hour (-1 = keep overnight)

input group "=== Daily protection ==="
input double            InpMaxDailyLossMoney  = 0;    // Max daily loss (account currency, 0 = off)
input double            InpMaxDailyLossPct    = 3.0;  // Max daily loss (% of equity, 0 = off)
input double            InpMaxDailyProfitMoney= 0;    // Daily profit target (0 = off)
input int               InpCooldownBars       = 2;    // Bars to wait after a losing trade

//+------------------------------------------------------------------+
//| Globals                                                           |
//+------------------------------------------------------------------+
CRangeDetector   g_range_detector;
CMarketFilters   g_filters;
CRiskManager     g_risk;
CTradeExecutor   g_executor;
CPositionManager g_positions;

int              g_atr_handle    = INVALID_HANDLE;
datetime         g_last_bar_time = 0;
RangeInfo        g_range;
bool             g_long_taken    = false;
bool             g_short_taken   = false;
datetime         g_range_day     = 0;
int              g_positions_seen = 0;

const string     PANEL_PREFIX = "GRB_";

//+------------------------------------------------------------------+
//| Builds the settings structs from the inputs.                      |
//+------------------------------------------------------------------+
RangeSettings BuildRangeSettings(void)
  {
   RangeSettings settings;
   settings.source             = InpRangeSource;
   settings.timeframe          = InpTimeframe;
   settings.session_start_hour = InpSessionStartHour;
   settings.session_start_min  = InpSessionStartMinute;
   settings.session_end_hour   = InpSessionEndHour;
   settings.session_end_min    = InpSessionEndMinute;
   settings.consolidation_bars = InpConsolidationBars;
   settings.min_width_points   = InpMinRangePoints;
   settings.max_width_points   = InpMaxRangePoints;
   settings.max_width_atr      = InpMaxRangeAtr;
   return settings;
  }

FilterSettings BuildFilterSettings(void)
  {
   FilterSettings settings;
   settings.max_spread_points = InpMaxSpreadPoints;
   settings.min_atr_points    = InpMinAtrPoints;
   settings.max_atr_points    = InpMaxAtrPoints;
   settings.use_trade_window  = InpUseTradeWindow;
   settings.trade_start_hour  = InpTradeStartHour;
   settings.trade_end_hour    = InpTradeEndHour;
   settings.trade_monday      = InpTradeMonday;
   settings.trade_tuesday     = InpTradeTuesday;
   settings.trade_wednesday   = InpTradeWednesday;
   settings.trade_thursday    = InpTradeThursday;
   settings.trade_friday      = InpTradeFriday;
   settings.close_all_hour    = InpCloseAllHour;
   return settings;
  }

RiskSettings BuildRiskSettings(void)
  {
   RiskSettings settings;
   settings.lots                     = InpLots;
   settings.max_positions            = InpMaxPositions;
   settings.max_trades_per_day       = InpMaxTradesPerDay;
   settings.max_daily_loss_money     = InpMaxDailyLossMoney;
   settings.max_daily_loss_percent   = InpMaxDailyLossPct;
   settings.max_daily_profit_money   = InpMaxDailyProfitMoney;
   settings.cooldown_bars_after_loss = InpCooldownBars;
   return settings;
  }

ExitSettings BuildExitSettings(void)
  {
   ExitSettings settings;
   settings.sl_mode                  = InpSlMode;
   settings.sl_range_buffer_points   = InpSlRangeBufferPts;
   settings.sl_atr_multiplier        = InpSlAtrMultiplier;
   settings.sl_fixed_points          = InpSlFixedPoints;
   settings.sl_min_points            = InpSlMinPoints;
   settings.tp_mode                  = InpTpMode;
   settings.tp_range_multiplier      = InpTpRangeMultiplier;
   settings.tp_risk_reward           = InpTpRiskReward;
   settings.tp_atr_multiplier        = InpTpAtrMultiplier;
   settings.tp_fixed_points          = InpTpFixedPoints;
   settings.use_breakeven            = InpUseBreakeven;
   settings.breakeven_trigger_points = InpBreakevenTriggerPts;
   settings.breakeven_lock_points    = InpBreakevenLockPts;
   settings.use_trailing             = InpUseTrailing;
   settings.trailing_start_points    = InpTrailStartPts;
   settings.trailing_distance_points = InpTrailDistancePts;
   settings.trailing_step_points     = InpTrailStepPts;
   settings.use_partial_close        = InpUsePartialClose;
   settings.partial_trigger_points   = InpPartialTriggerPts;
   settings.partial_percent          = InpPartialPercent;
   return settings;
  }

//+------------------------------------------------------------------+
//| Input validation. Returns false to abort initialisation.          |
//+------------------------------------------------------------------+
bool ValidateInputs(void)
  {
   if(InpLots <= 0.0)
     {
      Print("Init error: InpLots must be > 0");
      return false;
     }
   const double min_lot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   if(InpLots < min_lot)
      PrintFormat("Warning: InpLots %.2f is below the broker minimum %.2f; %.2f will be used",
                  InpLots, min_lot, min_lot);
   if(InpMaxPositions < 1)
     {
      Print("Init error: InpMaxPositions must be >= 1");
      return false;
     }
   if(InpAtrPeriod < 1)
     {
      Print("Init error: InpAtrPeriod must be >= 1");
      return false;
     }
   if(InpRangeSource == RANGE_CONSOLIDATION && InpConsolidationBars < 2)
     {
      Print("Init error: InpConsolidationBars must be >= 2");
      return false;
     }
   if(!InpAllowLongs && !InpAllowShorts)
     {
      Print("Init error: both directions are disabled");
      return false;
     }
   if(InpUsePartialClose && (InpPartialPercent <= 0.0 || InpPartialPercent >= 100.0))
     {
      Print("Init error: InpPartialPercent must be between 0 and 100");
      return false;
     }
   if(InpSessionStartHour < 0 || InpSessionStartHour > 23 ||
      InpSessionEndHour < 0 || InpSessionEndHour > 23)
     {
      Print("Init error: session hours must be within 0..23");
      return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
//| Current ATR expressed in points.                                  |
//+------------------------------------------------------------------+
double AtrPoints(void)
  {
   if(g_atr_handle == INVALID_HANDLE)
      return 0.0;

   double buffer[];
   if(CopyBuffer(g_atr_handle, 0, 1, 1, buffer) != 1)
      return 0.0;

   const double point = CSymbolInfoHelper::Point(_Symbol);
   if(point <= 0.0)
      return 0.0;
   return buffer[0] / point;
  }

//+------------------------------------------------------------------+
//| True once per closed bar of the working timeframe.                 |
//+------------------------------------------------------------------+
bool IsNewBar(void)
  {
   const datetime current = (datetime)SeriesInfoInteger(_Symbol, InpTimeframe, SERIES_LASTBAR_DATE);
   if(current == g_last_bar_time)
      return false;
   g_last_bar_time = current;
   return true;
  }

//+------------------------------------------------------------------+
//| Rearms the setup when a new trading day starts.                    |
//+------------------------------------------------------------------+
void MaybeResetRange(void)
  {
   if(!InpResetRangeDaily)
      return;

   MqlDateTime now;
   TimeToStruct(TimeCurrent(), now);
   now.hour = 0;
   now.min  = 0;
   now.sec  = 0;
   const datetime today = StructToTime(now);

   if(today != g_range_day)
     {
      g_range_day   = today;
      g_long_taken  = false;
      g_short_taken = false;
     }
  }

//+------------------------------------------------------------------+
//| Decides the direction to trade, or WRONG_VALUE when there is none. |
//+------------------------------------------------------------------+
ENUM_ORDER_TYPE FindSignal(const RangeInfo &range)
  {
   if(!range.valid)
      return (ENUM_ORDER_TYPE)WRONG_VALUE;

   const double point  = CSymbolInfoHelper::Point(_Symbol);
   const double buffer = InpBreakoutBufferPts * point;
   const double upper  = range.high + buffer;
   const double lower  = range.low - buffer;

   //--- Confirmation source: last closed bar or the live price.
   double reference_high, reference_low;
   if(InpRequireCloseBeyond)
     {
      const double close_1 = iClose(_Symbol, InpTimeframe, 1);
      if(close_1 <= 0.0)
         return (ENUM_ORDER_TYPE)WRONG_VALUE;
      reference_high = close_1;
      reference_low  = close_1;
     }
   else
     {
      reference_high = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      reference_low  = SymbolInfoDouble(_Symbol, SYMBOL_BID);
     }

   const bool broke_up   = (reference_high > upper);
   const bool broke_down = (reference_low  < lower);

   if(InpEntryMode == ENTRY_BREAKOUT)
     {
      if(broke_up && InpAllowLongs && !(InpOneTradePerSide && g_long_taken))
         return ORDER_TYPE_BUY;
      if(broke_down && InpAllowShorts && !(InpOneTradePerSide && g_short_taken))
         return ORDER_TYPE_SELL;
     }
   else // ENTRY_REVERSION: fade the edges while price stays inside the range
     {
      if(broke_down && InpAllowLongs && !(InpOneTradePerSide && g_long_taken))
         return ORDER_TYPE_BUY;
      if(broke_up && InpAllowShorts && !(InpOneTradePerSide && g_short_taken))
         return ORDER_TYPE_SELL;
     }

   return (ENUM_ORDER_TYPE)WRONG_VALUE;
  }

//+------------------------------------------------------------------+
//| Draws the range and a small status panel.                          |
//+------------------------------------------------------------------+
void UpdatePanel(const RangeInfo &range, const double atr_points, const string status)
  {
   if(!InpShowPanel)
      return;

   const string label = PANEL_PREFIX + "status";
   if(ObjectFind(0, label) < 0)
     {
      ObjectCreate(0, label, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, label, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, label, OBJPROP_XDISTANCE, 12);
      ObjectSetInteger(0, label, OBJPROP_YDISTANCE, 20);
      ObjectSetInteger(0, label, OBJPROP_FONTSIZE, 9);
      ObjectSetInteger(0, label, OBJPROP_COLOR, clrGold);
      ObjectSetInteger(0, label, OBJPROP_SELECTABLE, false);
     }

   const string text = StringFormat(
                          "GoldRangeBreakout | range %s | width %.0f pts | ATR %.0f pts | spread %.0f | trades %d | day P/L %.2f | %s",
                          range.valid ? "OK" : "n/a", range.width_points, atr_points,
                          CSymbolInfoHelper::SpreadPoints(_Symbol), g_risk.TradesToday(),
                          g_risk.DayProfit(), status);
   ObjectSetString(0, label, OBJPROP_TEXT, text);

   //--- Range boundaries.
   const string high_line = PANEL_PREFIX + "high";
   const string low_line  = PANEL_PREFIX + "low";
   if(range.valid)
     {
      if(ObjectFind(0, high_line) < 0)
        {
         ObjectCreate(0, high_line, OBJ_HLINE, 0, 0, range.high);
         ObjectSetInteger(0, high_line, OBJPROP_COLOR, clrDodgerBlue);
         ObjectSetInteger(0, high_line, OBJPROP_STYLE, STYLE_DOT);
        }
      if(ObjectFind(0, low_line) < 0)
        {
         ObjectCreate(0, low_line, OBJ_HLINE, 0, 0, range.low);
         ObjectSetInteger(0, low_line, OBJPROP_COLOR, clrTomato);
         ObjectSetInteger(0, low_line, OBJPROP_STYLE, STYLE_DOT);
        }
      ObjectSetDouble(0, high_line, OBJPROP_PRICE, range.high);
      ObjectSetDouble(0, low_line, OBJPROP_PRICE, range.low);
     }

   ChartRedraw(0);
  }

void RemovePanel(void)
  {
   ObjectsDeleteAll(0, PANEL_PREFIX);
   ChartRedraw(0);
  }

//+------------------------------------------------------------------+
//| Expert initialisation                                              |
//+------------------------------------------------------------------+
int OnInit(void)
  {
   if(!ValidateInputs())
      return INIT_PARAMETERS_INCORRECT;

   g_atr_handle = iATR(_Symbol, InpTimeframe, InpAtrPeriod);
   if(g_atr_handle == INVALID_HANDLE)
     {
      Print("Init error: could not create the ATR handle");
      return INIT_FAILED;
     }

   const RangeSettings  range_settings  = BuildRangeSettings();
   const FilterSettings filter_settings = BuildFilterSettings();
   const RiskSettings   risk_settings   = BuildRiskSettings();
   const ExitSettings   exit_settings   = BuildExitSettings();

   g_range_detector.Init(_Symbol, range_settings);
   g_filters.Init(_Symbol, filter_settings);
   g_risk.Init(_Symbol, InpMagicNumber, risk_settings);
   g_executor.Init(_Symbol, InpMagicNumber, exit_settings, InpDeviationPoints,
                   (ENUM_ORDER_TYPE_FILLING)WRONG_VALUE);
   g_positions.Init(_Symbol, InpMagicNumber, exit_settings, GetPointer(g_executor));

   g_positions_seen = g_executor.CountPositions();
   g_last_bar_time  = 0;

   PrintFormat("GoldRangeBreakout initialised on %s %s (magic %I64d, lots %.2f)",
               _Symbol, EnumToString(InpTimeframe), InpMagicNumber,
               CSymbolInfoHelper::NormalizeVolume(_Symbol, InpLots));
   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
//| Expert deinitialisation                                            |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(g_atr_handle != INVALID_HANDLE)
      IndicatorRelease(g_atr_handle);
   RemovePanel();
  }

//+------------------------------------------------------------------+
//| Main tick handler                                                  |
//+------------------------------------------------------------------+
void OnTick(void)
  {
   g_risk.Refresh();
   MaybeResetRange();

   //--- Manage what is already open on every tick.
   g_positions.Manage();

   const double atr_points = AtrPoints();
   const int    open_now   = g_executor.CountPositions();

   //--- A position disappeared: drop its bookkeeping.
   if(open_now < g_positions_seen)
      g_positions.Cleanup();
   g_positions_seen = open_now;

   //--- Time-based flat rule.
   if(g_filters.ShouldCloseForTime() && open_now > 0)
     {
      const int closed = g_executor.CloseAll();
      if(closed > 0)
         PrintFormat("Closed %d position(s): flat-by hour %d reached", closed, InpCloseAllHour);
      return;
     }

   //--- The range and the entry logic are only evaluated on a closed bar.
   const bool new_bar = IsNewBar();
   if(!new_bar)
     {
      UpdatePanel(g_range, atr_points, "holding");
      return;
     }
   g_range = g_range_detector.Detect(atr_points);

   string status = "waiting";

   if(!g_range.valid)
      status = (g_range.reject_reason == "") ? "no range yet" : g_range.reject_reason;
   else if(!g_risk.EntryAllowed(open_now, InpTimeframe))
      status = g_risk.LastBlockReason();
   else if(!g_filters.EntryAllowed(atr_points))
      status = g_filters.LastBlockReason();
   else
     {
      const ENUM_ORDER_TYPE signal = FindSignal(g_range);
      if(signal == (ENUM_ORDER_TYPE)WRONG_VALUE)
         status = "range intact";
      else
        {
         const double volume = g_risk.NextVolume();
         const TradeRequestInfo request = g_executor.BuildRequest(signal, volume,
                                          g_range.width_points, atr_points, InpTradeComment);
         if(g_executor.Open(request))
           {
            g_risk.RegisterTrade();
            if(signal == ORDER_TYPE_BUY)
               g_long_taken = true;
            else
               g_short_taken = true;
            g_positions_seen = g_executor.CountPositions();
            status = "entry sent";
            PrintFormat("%s %.2f lots @ %.2f | SL %.2f | TP %.2f | range %.2f-%.2f (%.0f pts)",
                        (signal == ORDER_TYPE_BUY) ? "BUY" : "SELL", request.volume, request.price,
                        request.sl, request.tp, g_range.low, g_range.high, g_range.width_points);
           }
         else
           {
            status = "order rejected";
            PrintFormat("Order rejected: %s", g_executor.LastError());
           }
        }
     }

   if(InpVerboseLog && status != "entry sent" && status != "range intact")
      PrintFormat("No entry this bar: %s", status);

   UpdatePanel(g_range, atr_points, status);
  }

//+------------------------------------------------------------------+
//| Trade transaction handler: keeps the cooldown honest.              |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD)
      return;
   if(trans.symbol != _Symbol)
      return;

   if(!HistoryDealSelect(trans.deal))
      return;
   if(HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != InpMagicNumber)
      return;

   const ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
   if(entry == DEAL_ENTRY_IN)
      return;

   const double profit = HistoryDealGetDouble(trans.deal, DEAL_PROFIT)
                         + HistoryDealGetDouble(trans.deal, DEAL_SWAP)
                         + HistoryDealGetDouble(trans.deal, DEAL_COMMISSION);
   if(profit < 0.0)
      g_risk.RegisterLoss();
  }
