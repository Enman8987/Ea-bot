//+------------------------------------------------------------------+
//|                                                MarketFilters.mqh |
//|   Spread, volatility, trading-window and weekday entry filters.   |
//+------------------------------------------------------------------+
#property strict

#include "Config.mqh"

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
