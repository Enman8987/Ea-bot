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

//--- Single-file build: all modules inlined (no include folder needed).
#include <Trade/Trade.mqh>

//+------------------------------------------------------------------+
//|                                                       Config.mqh |
//|            Shared enums and settings for the GoldRangeBreakout EA |
//+------------------------------------------------------------------+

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

//+------------------------------------------------------------------+
//|                                                RangeDetector.mqh |
//|   Builds the reference price range the EA trades breakouts from.  |
//+------------------------------------------------------------------+


//--- Result of a range measurement.
struct RangeInfo
  {
   bool     valid;         // True when the range passed every width check
   double   high;
   double   low;
   double   width_points;
   datetime from;          // Time of the first bar included
   datetime to;            // Time of the last bar included
   int      bars;          // Number of bars measured
   string   reject_reason; // Human readable reason when valid == false
  };

//+------------------------------------------------------------------+
//| Measures a consolidation or session range on a given symbol.      |
//+------------------------------------------------------------------+
class CRangeDetector
  {
private:
   string          m_symbol;
   RangeSettings   m_settings;

   //--- Fills high/low from a rates array.
   void            Extremes(const MqlRates &rates[], const int count,
                            double &high, double &low) const
     {
      high = -DBL_MAX;
      low  = DBL_MAX;
      for(int i = 0; i < count; i++)
        {
         if(rates[i].high > high)
            high = rates[i].high;
         if(rates[i].low < low)
            low = rates[i].low;
        }
     }

   //--- Range over the last N closed bars.
   bool            MeasureConsolidation(RangeInfo &info) const
     {
      const int bars = m_settings.consolidation_bars;
      if(bars < 2)
        {
         info.reject_reason = "consolidation_bars must be >= 2";
         return false;
        }

      MqlRates rates[];
      //--- Shift 1 so the still-forming bar never changes the range.
      const int copied = CopyRates(m_symbol, m_settings.timeframe, 1, bars, rates);
      if(copied < bars)
        {
         info.reject_reason = StringFormat("not enough history (%d/%d bars)", copied, bars);
         return false;
        }

      double high, low;
      Extremes(rates, copied, high, low);
      info.high  = high;
      info.low   = low;
      info.from  = rates[0].time;
      info.to    = rates[copied - 1].time;
      info.bars  = copied;
      return true;
     }

   //--- Range over a fixed daily time window (server time).
   bool            MeasureSession(RangeInfo &info) const
     {
      datetime start, end;
      if(!SessionBounds(start, end))
        {
         info.reject_reason = "session window has not completed yet";
         return false;
        }

      MqlRates rates[];
      const int copied = CopyRates(m_symbol, m_settings.timeframe, start, end, rates);
      if(copied <= 0)
        {
         info.reject_reason = "no bars inside the session window";
         return false;
        }

      double high, low;
      Extremes(rates, copied, high, low);
      info.high = high;
      info.low  = low;
      info.from = rates[0].time;
      info.to   = rates[copied - 1].time;
      info.bars = copied;
      return true;
     }

public:
                     CRangeDetector(void) : m_symbol(NULL) {}

   void              Init(const string symbol, const RangeSettings &settings)
     {
      m_symbol   = symbol;
      m_settings = settings;
     }

   //--- Start/end of today's session window. Returns false before it closes.
   bool              SessionBounds(datetime &start, datetime &end) const
     {
      MqlDateTime now;
      TimeToStruct(TimeCurrent(), now);

      MqlDateTime from = now;
      from.hour = m_settings.session_start_hour;
      from.min  = m_settings.session_start_min;
      from.sec  = 0;

      MqlDateTime to = now;
      to.hour = m_settings.session_end_hour;
      to.min  = m_settings.session_end_min;
      to.sec  = 0;

      start = StructToTime(from);
      end   = StructToTime(to);

      //--- Window crossing midnight: it started on the previous day.
      if(end <= start)
         start -= 86400;

      return (TimeCurrent() >= end);
     }

   //--- True while the clock is inside the session window being measured.
   bool              InsideSession(void) const
     {
      MqlDateTime now;
      TimeToStruct(TimeCurrent(), now);
      const int minutes = now.hour * 60 + now.min;
      const int from    = m_settings.session_start_hour * 60 + m_settings.session_start_min;
      const int to      = m_settings.session_end_hour * 60 + m_settings.session_end_min;

      if(from <= to)
         return (minutes >= from && minutes < to);
      //--- Window crossing midnight.
      return (minutes >= from || minutes < to);
     }

   //--- Measures the range and validates its width.
   RangeInfo         Detect(const double atr_points) const
     {
      RangeInfo info;
      info.valid         = false;
      info.high          = 0.0;
      info.low           = 0.0;
      info.width_points  = 0.0;
      info.from          = 0;
      info.to            = 0;
      info.bars          = 0;
      info.reject_reason = "";

      const bool measured = (m_settings.source == RANGE_SESSION)
                            ? MeasureSession(info)
                            : MeasureConsolidation(info);
      if(!measured)
         return info;

      const double point = CSymbolInfoHelper::Point(m_symbol);
      if(point <= 0.0)
        {
         info.reject_reason = "invalid symbol point size";
         return info;
        }

      info.width_points = (info.high - info.low) / point;

      if(info.width_points <= 0.0)
        {
         info.reject_reason = "degenerate range";
         return info;
        }
      if(m_settings.min_width_points > 0.0 && info.width_points < m_settings.min_width_points)
        {
         info.reject_reason = StringFormat("range too tight (%.0f < %.0f pts)",
                                           info.width_points, m_settings.min_width_points);
         return info;
        }
      if(m_settings.max_width_points > 0.0 && info.width_points > m_settings.max_width_points)
        {
         info.reject_reason = StringFormat("range too wide (%.0f > %.0f pts)",
                                           info.width_points, m_settings.max_width_points);
         return info;
        }
      if(m_settings.max_width_atr > 0.0 && atr_points > 0.0 &&
         info.width_points > m_settings.max_width_atr * atr_points)
        {
         info.reject_reason = StringFormat("range %.0f pts exceeds %.2f x ATR (%.0f pts)",
                                           info.width_points, m_settings.max_width_atr, atr_points);
         return info;
        }

      info.valid = true;
      return info;
     }
  };

//+------------------------------------------------------------------+
//|                                                MarketFilters.mqh |
//|   Spread, volatility, trading-window and weekday entry filters.   |
//+------------------------------------------------------------------+


//+------------------------------------------------------------------+
//| Decides whether the current market conditions allow a new entry.  |
//+------------------------------------------------------------------+
class CMarketFilters
  {
private:
   string          m_symbol;
   FilterSettings  m_settings;
   string          m_last_block_reason;

public:
                     CMarketFilters(void) : m_symbol(NULL), m_last_block_reason("") {}

   void              Init(const string symbol, const FilterSettings &settings)
     {
      m_symbol   = symbol;
      m_settings = settings;
     }

   string            LastBlockReason(void) const { return m_last_block_reason; }

   //--- True when the weekday is enabled for trading.
   bool              WeekdayAllowed(void) const
     {
      MqlDateTime now;
      TimeToStruct(TimeCurrent(), now);
      switch(now.day_of_week)
        {
         case 1:
            return m_settings.trade_monday;
         case 2:
            return m_settings.trade_tuesday;
         case 3:
            return m_settings.trade_wednesday;
         case 4:
            return m_settings.trade_thursday;
         case 5:
            return m_settings.trade_friday;
         default:
            return false; // Weekend
        }
     }

   //--- True when the clock is inside the configured trading window.
   bool              InsideTradeWindow(void) const
     {
      if(!m_settings.use_trade_window)
         return true;

      MqlDateTime now;
      TimeToStruct(TimeCurrent(), now);
      const int start = m_settings.trade_start_hour;
      const int end   = m_settings.trade_end_hour;

      if(start == end)
         return true;
      if(start < end)
         return (now.hour >= start && now.hour < end);
      //--- Window crossing midnight.
      return (now.hour >= start || now.hour < end);
     }

   //--- True once the configured flat-by hour is reached.
   bool              ShouldCloseForTime(void) const
     {
      if(m_settings.close_all_hour < 0)
         return false;
      MqlDateTime now;
      TimeToStruct(TimeCurrent(), now);
      return (now.hour >= m_settings.close_all_hour);
     }

   //--- Full entry gate. Sets LastBlockReason() when it returns false.
   bool              EntryAllowed(const double atr_points)
     {
      m_last_block_reason = "";

      if(!WeekdayAllowed())
        {
         m_last_block_reason = "weekday disabled";
         return false;
        }
      if(!InsideTradeWindow())
        {
         m_last_block_reason = "outside trading window";
         return false;
        }

      const double spread = CSymbolInfoHelper::SpreadPoints(m_symbol);
      if(m_settings.max_spread_points > 0.0 && spread > m_settings.max_spread_points)
        {
         m_last_block_reason = StringFormat("spread %.0f > %.0f pts",
                                            spread, m_settings.max_spread_points);
         return false;
        }
      if(m_settings.min_atr_points > 0.0 && atr_points < m_settings.min_atr_points)
        {
         m_last_block_reason = StringFormat("ATR %.0f < %.0f pts (market too quiet)",
                                            atr_points, m_settings.min_atr_points);
         return false;
        }
      if(m_settings.max_atr_points > 0.0 && atr_points > m_settings.max_atr_points)
        {
         m_last_block_reason = StringFormat("ATR %.0f > %.0f pts (market too wild)",
                                            atr_points, m_settings.max_atr_points);
         return false;
        }
      const ENUM_SYMBOL_TRADE_MODE trade_mode =
         (ENUM_SYMBOL_TRADE_MODE)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_MODE);
      if(trade_mode != SYMBOL_TRADE_MODE_FULL && trade_mode != SYMBOL_TRADE_MODE_LONGONLY &&
         trade_mode != SYMBOL_TRADE_MODE_SHORTONLY)
        {
         m_last_block_reason = "symbol trading disabled by broker";
         return false;
        }

      return true;
     }
  };

//+------------------------------------------------------------------+
//|                                                  RiskManager.mqh |
//|   Daily loss/profit limits, trade counting and loss cooldown.     |
//+------------------------------------------------------------------+


//+------------------------------------------------------------------+
//| Tracks the trading day and blocks entries once limits are hit.    |
//+------------------------------------------------------------------+
class CRiskManager
  {
private:
   string        m_symbol;
   long          m_magic;
   RiskSettings  m_settings;

   datetime      m_day_start;        // Midnight of the tracked day (server time)
   double        m_day_start_equity;
   int           m_trades_today;
   datetime      m_last_loss_time;
   string        m_last_block_reason;

   //--- Midnight of the day the given time belongs to.
   datetime      DayStart(const datetime when) const
     {
      MqlDateTime parts;
      TimeToStruct(when, parts);
      parts.hour = 0;
      parts.min  = 0;
      parts.sec  = 0;
      return StructToTime(parts);
     }

   //--- Realised profit of this EA's deals since the start of the day.
   double        ClosedProfitToday(void) const
     {
      if(!HistorySelect(m_day_start, TimeCurrent()))
         return 0.0;

      double profit = 0.0;
      const int deals = HistoryDealsTotal();
      for(int i = 0; i < deals; i++)
        {
         const ulong ticket = HistoryDealGetTicket(i);
         if(ticket == 0)
            continue;
         if(HistoryDealGetInteger(ticket, DEAL_MAGIC) != m_magic)
            continue;
         if(HistoryDealGetString(ticket, DEAL_SYMBOL) != m_symbol)
            continue;
         const ENUM_DEAL_ENTRY entry =
            (ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY);
         if(entry == DEAL_ENTRY_IN)
            continue; // Opening deals carry no result

         profit += HistoryDealGetDouble(ticket, DEAL_PROFIT)
                   + HistoryDealGetDouble(ticket, DEAL_SWAP)
                   + HistoryDealGetDouble(ticket, DEAL_COMMISSION);
        }
      return profit;
     }

   //--- Floating profit of this EA's open positions.
   double        OpenProfit(void) const
     {
      double profit = 0.0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         const ulong ticket = PositionGetTicket(i);
         if(ticket == 0)
            continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic)
            continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol)
            continue;
         profit += PositionGetDouble(POSITION_PROFIT)
                   + PositionGetDouble(POSITION_SWAP);
        }
      return profit;
     }

public:
                  CRiskManager(void) : m_symbol(NULL), m_magic(0), m_day_start(0),
                                       m_day_start_equity(0.0), m_trades_today(0),
                                       m_last_loss_time(0), m_last_block_reason("") {}

   void           Init(const string symbol, const long magic, const RiskSettings &settings)
     {
      m_symbol   = symbol;
      m_magic    = magic;
      m_settings = settings;
      StartNewDay();
     }

   string         LastBlockReason(void) const { return m_last_block_reason; }
   int            TradesToday(void)     const { return m_trades_today; }
   double         DayStartEquity(void)  const { return m_day_start_equity; }

   //--- Resets the daily counters; called on init and on each date change.
   void           StartNewDay(void)
     {
      m_day_start        = DayStart(TimeCurrent());
      m_day_start_equity = AccountInfoDouble(ACCOUNT_EQUITY);
      m_trades_today     = 0;
     }

   //--- Detects the date rollover. Call once per tick.
   void           Refresh(void)
     {
      if(DayStart(TimeCurrent()) != m_day_start)
         StartNewDay();
     }

   void           RegisterTrade(void)          { m_trades_today++; }
   void           RegisterLoss(void)           { m_last_loss_time = TimeCurrent(); }

   //--- Day result including floating P/L, in account currency.
   double         DayProfit(void) const        { return ClosedProfitToday() + OpenProfit(); }

   //--- Volume for the next trade (fixed lot, clamped to the broker's grid).
   double         NextVolume(void) const
     {
      return CSymbolInfoHelper::NormalizeVolume(m_symbol, m_settings.lots);
     }

   //--- True while the post-loss cooldown is still running.
   bool           InCooldown(const ENUM_TIMEFRAMES timeframe) const
     {
      if(m_settings.cooldown_bars_after_loss <= 0 || m_last_loss_time == 0)
         return false;
      const int seconds = PeriodSeconds(timeframe) * m_settings.cooldown_bars_after_loss;
      return (TimeCurrent() - m_last_loss_time < seconds);
     }

   //--- Entry gate for risk limits. Sets LastBlockReason() when false.
   bool           EntryAllowed(const int open_positions, const ENUM_TIMEFRAMES timeframe)
     {
      m_last_block_reason = "";

      if(open_positions >= m_settings.max_positions)
        {
         m_last_block_reason = StringFormat("position limit reached (%d)", m_settings.max_positions);
         return false;
        }
      if(m_settings.max_trades_per_day > 0 && m_trades_today >= m_settings.max_trades_per_day)
        {
         m_last_block_reason = StringFormat("daily trade limit reached (%d)", m_trades_today);
         return false;
        }
      if(InCooldown(timeframe))
        {
         m_last_block_reason = "cooldown after loss";
         return false;
        }
      if(!AccountInfoInteger(ACCOUNT_TRADE_ALLOWED))
        {
         m_last_block_reason = "trading not allowed on the account";
         return false;
        }

      const double day_profit = DayProfit();
      if(m_settings.max_daily_loss_money > 0.0 && day_profit <= -m_settings.max_daily_loss_money)
        {
         m_last_block_reason = StringFormat("daily loss limit hit (%.2f)", day_profit);
         return false;
        }
      if(m_settings.max_daily_loss_percent > 0.0 && m_day_start_equity > 0.0)
        {
         const double loss_percent = -day_profit / m_day_start_equity * 100.0;
         if(loss_percent >= m_settings.max_daily_loss_percent)
           {
            m_last_block_reason = StringFormat("daily loss %.2f%% >= %.2f%%",
                                               loss_percent, m_settings.max_daily_loss_percent);
            return false;
           }
        }
      if(m_settings.max_daily_profit_money > 0.0 && day_profit >= m_settings.max_daily_profit_money)
        {
         m_last_block_reason = StringFormat("daily profit target reached (%.2f)", day_profit);
         return false;
        }

      return true;
     }
  };

//+------------------------------------------------------------------+
//|                                                 TradeExecutor.mqh |
//|   Order placement, SL/TP computation and position bookkeeping.     |
//+------------------------------------------------------------------+


//--- Everything needed to place one trade.
struct TradeRequestInfo
  {
   ENUM_ORDER_TYPE type;      // ORDER_TYPE_BUY or ORDER_TYPE_SELL
   double          volume;
   double          price;     // Reference price used for the SL/TP maths
   double          sl;
   double          tp;
   string          comment;
  };

//+------------------------------------------------------------------+
//| Wraps CTrade with SL/TP maths and broker-constraint clamping.      |
//+------------------------------------------------------------------+
class CTradeExecutor
  {
private:
   string        m_symbol;
   long          m_magic;
   ExitSettings  m_exits;
   CTrade        m_trade;
   string        m_last_error;

   //--- Minimum distance the broker accepts for SL/TP, in points.
   double        MinStopPoints(void) const
     {
      return MathMax(CSymbolInfoHelper::StopLevelPoints(m_symbol),
                     CSymbolInfoHelper::SpreadPoints(m_symbol) + 1.0);
     }

public:
                  CTradeExecutor(void) : m_symbol(NULL), m_magic(0), m_last_error("") {}

   void           Init(const string symbol, const long magic, const ExitSettings &exits,
                       const ulong deviation_points, const ENUM_ORDER_TYPE_FILLING filling)
     {
      m_symbol = symbol;
      m_magic  = magic;
      m_exits  = exits;

      m_trade.SetExpertMagicNumber((ulong)magic);
      m_trade.SetDeviationInPoints(deviation_points);
      m_trade.SetTypeFillingBySymbol(symbol);
      if(filling != WRONG_VALUE)
         m_trade.SetTypeFilling(filling);
      m_trade.SetAsyncMode(false);
      m_trade.LogLevel(LOG_LEVEL_ERRORS);
     }

   string         LastError(void) const { return m_last_error; }

   //--- Number of open positions belonging to this EA on this symbol.
   int            CountPositions(void) const
     {
      int count = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         const ulong ticket = PositionGetTicket(i);
         if(ticket == 0)
            continue;
         if(PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == m_symbol)
            count++;
        }
      return count;
     }

   //--- Stop loss distance in points for the given setup.
   double         StopDistancePoints(const double range_width_points, const double atr_points) const
     {
      double distance = 0.0;
      switch(m_exits.sl_mode)
        {
         case SL_RANGE_OPPOSITE:
            distance = range_width_points + m_exits.sl_range_buffer_points;
            break;
         case SL_ATR:
            distance = atr_points * m_exits.sl_atr_multiplier;
            break;
         case SL_FIXED_POINTS:
            distance = m_exits.sl_fixed_points;
            break;
        }
      distance = MathMax(distance, m_exits.sl_min_points);
      return MathMax(distance, MinStopPoints());
     }

   //--- Take profit distance in points for the given setup.
   double         TakeProfitDistancePoints(const double range_width_points, const double atr_points,
                                           const double sl_distance_points) const
     {
      double distance = 0.0;
      switch(m_exits.tp_mode)
        {
         case TP_RANGE_MULTIPLE:
            distance = range_width_points * m_exits.tp_range_multiplier;
            break;
         case TP_RISK_REWARD:
            distance = sl_distance_points * m_exits.tp_risk_reward;
            break;
         case TP_ATR:
            distance = atr_points * m_exits.tp_atr_multiplier;
            break;
         case TP_FIXED_POINTS:
            distance = m_exits.tp_fixed_points;
            break;
        }
      return MathMax(distance, MinStopPoints());
     }

   //--- Builds a market request with SL/TP already normalized.
   TradeRequestInfo BuildRequest(const ENUM_ORDER_TYPE type, const double volume,
                                 const double range_width_points, const double atr_points,
                                 const string comment) const
     {
      TradeRequestInfo request;
      request.type    = type;
      request.volume  = volume;
      request.comment = comment;

      const double point = CSymbolInfoHelper::Point(m_symbol);
      const bool   is_buy = (type == ORDER_TYPE_BUY);
      request.price = is_buy ? SymbolInfoDouble(m_symbol, SYMBOL_ASK)
                             : SymbolInfoDouble(m_symbol, SYMBOL_BID);

      const double sl_points = StopDistancePoints(range_width_points, atr_points);
      const double tp_points = TakeProfitDistancePoints(range_width_points, atr_points, sl_points);

      request.sl = is_buy ? request.price - sl_points * point
                          : request.price + sl_points * point;
      request.tp = is_buy ? request.price + tp_points * point
                          : request.price - tp_points * point;

      request.sl = CSymbolInfoHelper::NormalizePrice(m_symbol, request.sl);
      request.tp = CSymbolInfoHelper::NormalizePrice(m_symbol, request.tp);
      return request;
     }

   //--- Sends the market order. Returns false and sets LastError() on failure.
   bool           Open(const TradeRequestInfo &request)
     {
      m_last_error = "";
      const bool ok = (request.type == ORDER_TYPE_BUY)
                      ? m_trade.Buy(request.volume, m_symbol, 0.0, request.sl, request.tp, request.comment)
                      : m_trade.Sell(request.volume, m_symbol, 0.0, request.sl, request.tp, request.comment);
      if(!ok)
        {
         m_last_error = StringFormat("retcode=%u (%s)", m_trade.ResultRetcode(),
                                     m_trade.ResultRetcodeDescription());
         return false;
        }
      return true;
     }

   //--- Moves SL/TP of an open position.
   bool           Modify(const ulong ticket, const double sl, const double tp)
     {
      m_last_error = "";
      if(!m_trade.PositionModify(ticket,
                                 CSymbolInfoHelper::NormalizePrice(m_symbol, sl),
                                 CSymbolInfoHelper::NormalizePrice(m_symbol, tp)))
        {
         m_last_error = StringFormat("modify #%I64u retcode=%u (%s)", ticket,
                                     m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription());
         return false;
        }
      return true;
     }

   //--- Closes part of a position.
   bool           ClosePartial(const ulong ticket, const double volume)
     {
      m_last_error = "";
      if(!m_trade.PositionClosePartial(ticket, volume))
        {
         m_last_error = StringFormat("partial close #%I64u retcode=%u (%s)", ticket,
                                     m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription());
         return false;
        }
      return true;
     }

   //--- Closes every position of this EA on this symbol.
   int            CloseAll(void)
     {
      int closed = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         const ulong ticket = PositionGetTicket(i);
         if(ticket == 0)
            continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic)
            continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol)
            continue;
         if(m_trade.PositionClose(ticket))
            closed++;
         else
            m_last_error = StringFormat("close #%I64u retcode=%u (%s)", ticket,
                                        m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription());
        }
      return closed;
     }
  };

//+------------------------------------------------------------------+
//|                                               PositionManager.mqh |
//|   Breakeven, trailing stop and partial close for open positions.   |
//+------------------------------------------------------------------+


//+------------------------------------------------------------------+
//| Applies the in-trade management rules on every tick.               |
//+------------------------------------------------------------------+
class CPositionManager
  {
private:
   string          m_symbol;
   long            m_magic;
   ExitSettings    m_exits;
   CTradeExecutor *m_executor;

   //--- Tickets already partially closed, so it happens only once each.
   ulong           m_partialed[];

   bool            AlreadyPartialed(const ulong ticket) const
     {
      for(int i = ArraySize(m_partialed) - 1; i >= 0; i--)
         if(m_partialed[i] == ticket)
            return true;
      return false;
     }

   void            RememberPartial(const ulong ticket)
     {
      const int size = ArraySize(m_partialed);
      ArrayResize(m_partialed, size + 1);
      m_partialed[size] = ticket;
     }

   //--- Profit of the position in points (negative while losing).
   double          ProfitPoints(const bool is_buy, const double open_price) const
     {
      const double point = CSymbolInfoHelper::Point(m_symbol);
      if(point <= 0.0)
         return 0.0;
      const double current = is_buy ? SymbolInfoDouble(m_symbol, SYMBOL_BID)
                                    : SymbolInfoDouble(m_symbol, SYMBOL_ASK);
      return (is_buy ? (current - open_price) : (open_price - current)) / point;
     }

   //--- Broker-safe stop price: never closer to market than the stop level.
   bool            StopIsValid(const bool is_buy, const double stop_price) const
     {
      const double point = CSymbolInfoHelper::Point(m_symbol);
      const double min_distance = MathMax(CSymbolInfoHelper::StopLevelPoints(m_symbol), 1.0) * point;
      const double current = is_buy ? SymbolInfoDouble(m_symbol, SYMBOL_BID)
                                    : SymbolInfoDouble(m_symbol, SYMBOL_ASK);
      return is_buy ? (current - stop_price >= min_distance)
                    : (stop_price - current >= min_distance);
     }

   //--- Moves the stop to breakeven + lock once the trigger is reached.
   bool            ApplyBreakeven(const ulong ticket, const bool is_buy, const double open_price,
                                  const double current_sl, const double current_tp,
                                  const double profit_points)
     {
      if(!m_exits.use_breakeven)
         return false;
      if(profit_points < m_exits.breakeven_trigger_points)
         return false;

      const double point  = CSymbolInfoHelper::Point(m_symbol);
      const double target = is_buy ? open_price + m_exits.breakeven_lock_points * point
                                   : open_price - m_exits.breakeven_lock_points * point;

      //--- Only ever tighten the stop in the direction of profit.
      if(current_sl != 0.0)
        {
         if(is_buy && target <= current_sl)
            return false;
         if(!is_buy && target >= current_sl)
            return false;
        }
      if(!StopIsValid(is_buy, target))
         return false;

      return m_executor.Modify(ticket, target, current_tp);
     }

   //--- Trails the stop behind price once the start distance is covered.
   bool            ApplyTrailing(const ulong ticket, const bool is_buy, const double current_sl,
                                  const double current_tp, const double profit_points)
     {
      if(!m_exits.use_trailing)
         return false;
      if(profit_points < m_exits.trailing_start_points)
         return false;

      const double point   = CSymbolInfoHelper::Point(m_symbol);
      const double current = is_buy ? SymbolInfoDouble(m_symbol, SYMBOL_BID)
                                    : SymbolInfoDouble(m_symbol, SYMBOL_ASK);
      const double target  = is_buy ? current - m_exits.trailing_distance_points * point
                                    : current + m_exits.trailing_distance_points * point;

      //--- Respect the minimum step so we do not spam modify requests.
      const double step = MathMax(m_exits.trailing_step_points, 1.0) * point;
      if(current_sl != 0.0)
        {
         if(is_buy && target - current_sl < step)
            return false;
         if(!is_buy && current_sl - target < step)
            return false;
        }
      if(!StopIsValid(is_buy, target))
         return false;

      return m_executor.Modify(ticket, target, current_tp);
     }

   //--- Books part of the position once the trigger is reached.
   bool            ApplyPartialClose(const ulong ticket, const double volume,
                                     const double profit_points)
     {
      if(!m_exits.use_partial_close)
         return false;
      if(profit_points < m_exits.partial_trigger_points)
         return false;
      if(AlreadyPartialed(ticket))
         return false;

      const double step    = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_STEP);
      const double min_lot = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
      double to_close = CSymbolInfoHelper::NormalizeVolume(m_symbol,
                        volume * m_exits.partial_percent / 100.0);

      //--- A partial close needs at least one lot step left on both sides.
      if(to_close < min_lot || volume - to_close < min_lot ||
         (step > 0.0 && volume - to_close < step))
        {
         RememberPartial(ticket); // Volume too small to split; do not retry.
         return false;
        }

      if(!m_executor.ClosePartial(ticket, to_close))
         return false;

      RememberPartial(ticket);
      return true;
     }

public:
                    CPositionManager(void) : m_symbol(NULL), m_magic(0), m_executor(NULL) {}

   void             Init(const string symbol, const long magic, const ExitSettings &exits,
                         CTradeExecutor *executor)
     {
      m_symbol   = symbol;
      m_magic    = magic;
      m_exits    = exits;
      m_executor = executor;
      ArrayResize(m_partialed, 0);
     }

   //--- Runs the management rules over every position owned by this EA.
   void             Manage(void)
     {
      if(m_executor == NULL)
         return;

      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         const ulong ticket = PositionGetTicket(i);
         if(ticket == 0)
            continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic)
            continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol)
            continue;

         const ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         const bool   is_buy      = (type == POSITION_TYPE_BUY);
         const double open_price  = PositionGetDouble(POSITION_PRICE_OPEN);
         const double current_sl  = PositionGetDouble(POSITION_SL);
         const double current_tp  = PositionGetDouble(POSITION_TP);
         const double volume      = PositionGetDouble(POSITION_VOLUME);
         const double profit_pts  = ProfitPoints(is_buy, open_price);

         ApplyPartialClose(ticket, volume, profit_pts);

         //--- Breakeven first: while it applies, trailing would be looser.
         if(!ApplyBreakeven(ticket, is_buy, open_price, current_sl, current_tp, profit_pts))
            ApplyTrailing(ticket, is_buy, current_sl, current_tp, profit_pts);
        }
     }

   //--- Drops bookkeeping for tickets that are no longer open.
   void             Cleanup(void)
     {
      ulong still_open[];
      ArrayResize(still_open, 0);
      for(int i = ArraySize(m_partialed) - 1; i >= 0; i--)
        {
         if(PositionSelectByTicket(m_partialed[i]))
           {
            const int size = ArraySize(still_open);
            ArrayResize(still_open, size + 1);
            still_open[size] = m_partialed[i];
           }
        }
      ArrayResize(m_partialed, ArraySize(still_open));
      if(ArraySize(still_open) > 0)
         ArrayCopy(m_partialed, still_open);
     }
  };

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
