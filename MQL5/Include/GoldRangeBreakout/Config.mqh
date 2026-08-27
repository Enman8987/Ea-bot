//+------------------------------------------------------------------+
//|                                                       Config.mqh |
//|            Shared enums and settings for the GoldRangeBreakout EA |
//+------------------------------------------------------------------+
#property copyright "GoldRangeBreakout"
#property strict

//--- How the reference range is built.
enum ENUM_RANGE_SOURCE
  {
   RANGE_SESSION      = 0, // Fixed time window (e.g. Asian session)
   RANGE_CONSOLIDATION= 1  // Last N bars of the working timeframe
  };

//--- What the EA does when price leaves the range.
enum ENUM_ENTRY_MODE
  {
   ENTRY_BREAKOUT  = 0, // Buy above the range high / sell below the range low
   ENTRY_REVERSION = 1  // Sell at the range high / buy at the range low
  };

//--- Stop loss placement.
enum ENUM_SL_MODE
  {
   SL_RANGE_OPPOSITE = 0, // Opposite side of the range (plus a buffer)
   SL_ATR            = 1, // ATR multiple
   SL_FIXED_POINTS    = 2  // Fixed distance in points
  };

//--- Take profit placement.
enum ENUM_TP_MODE
  {
   TP_RANGE_MULTIPLE = 0, // Multiple of the range width
   TP_RISK_REWARD    = 1, // Multiple of the stop loss distance
   TP_ATR            = 2, // ATR multiple
   TP_FIXED_POINTS   = 3  // Fixed distance in points
  };

//--- Aggregated, already validated configuration handed to the helper classes.
struct RangeSettings
  {
   ENUM_RANGE_SOURCE source;
   ENUM_TIMEFRAMES   timeframe;         // Timeframe used to measure the range
   int               session_start_hour; // Server time, RANGE_SESSION only
   int               session_start_min;
   int               session_end_hour;
   int               session_end_min;
   int               consolidation_bars; // RANGE_CONSOLIDATION only
   double            min_width_points;   // Reject ranges that are too tight
   double            max_width_points;   // Reject ranges that are too wide
   double            max_width_atr;      // Reject ranges wider than N * ATR (0 = off)
  };

struct FilterSettings
  {
   double            max_spread_points;  // 0 = off
   double            min_atr_points;     // 0 = off
   double            max_atr_points;     // 0 = off
   bool              use_trade_window;
   int               trade_start_hour;   // Server time
   int               trade_end_hour;
   bool              trade_monday;
   bool              trade_tuesday;
   bool              trade_wednesday;
   bool              trade_thursday;
   bool              trade_friday;
   int               close_all_hour;     // -1 = keep positions overnight
  };

struct RiskSettings
  {
   double            lots;
   int               max_positions;          // Concurrent positions for this EA
   int               max_trades_per_day;     // 0 = unlimited
   double            max_daily_loss_money;   // 0 = off, account currency
   double            max_daily_loss_percent; // 0 = off, percent of start-of-day equity
   double            max_daily_profit_money; // 0 = off, stop trading once reached
   int               cooldown_bars_after_loss;
  };

struct ExitSettings
  {
   ENUM_SL_MODE      sl_mode;
   double            sl_range_buffer_points;
   double            sl_atr_multiplier;
   double            sl_fixed_points;
   double            sl_min_points;         // Floor applied to every SL distance
   ENUM_TP_MODE      tp_mode;
   double            tp_range_multiplier;
   double            tp_risk_reward;
   double            tp_atr_multiplier;
   double            tp_fixed_points;
   bool              use_breakeven;
   double            breakeven_trigger_points;
   double            breakeven_lock_points;
   bool              use_trailing;
   double            trailing_start_points;
   double            trailing_distance_points;
   double            trailing_step_points;
   bool              use_partial_close;
   double            partial_trigger_points;
   double            partial_percent;       // Percent of the original volume
  };

//+------------------------------------------------------------------+
//| Utility helpers shared by the modules.                            |
//+------------------------------------------------------------------+
class CSymbolInfoHelper
  {
public:
   //--- Point size of the traded symbol.
   static double     Point(const string symbol)
     {
      return SymbolInfoDouble(symbol, SYMBOL_POINT);
     }

   //--- Current spread expressed in points.
   static double     SpreadPoints(const string symbol)
     {
      const double point = Point(symbol);
      if(point <= 0.0)
         return 0.0;
      const double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
      const double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
      return (ask - bid) / point;
     }

   //--- Broker stop level (minimum SL/TP distance) in points.
   static double     StopLevelPoints(const string symbol)
     {
      return (double)SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
     }

   //--- Broker freeze level in points.
   static double     FreezeLevelPoints(const string symbol)
     {
      return (double)SymbolInfoInteger(symbol, SYMBOL_TRADE_FREEZE_LEVEL);
     }

   //--- Round a price to the symbol tick size so the server accepts it.
   static double     NormalizePrice(const string symbol, const double price)
     {
      const double tick = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tick <= 0.0)
         return NormalizeDouble(price, (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS));
      return NormalizeDouble(MathRound(price / tick) * tick,
                             (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS));
     }

   //--- Clamp a volume into the broker's min/max/step grid.
   static double     NormalizeVolume(const string symbol, const double volume)
     {
      const double min_lot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
      const double max_lot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
      const double step    = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);

      double result = volume;
      if(step > 0.0)
         result = MathFloor(volume / step + 0.0000001) * step;
      result = MathMax(min_lot, MathMin(max_lot, result));

      const int volume_digits = (step >= 1.0) ? 0 : (int)MathCeil(-MathLog10(step));
      return NormalizeDouble(result, volume_digits);
     }
  };
