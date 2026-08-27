//+------------------------------------------------------------------+
//|                                                RangeDetector.mqh |
//|   Builds the reference price range the EA trades breakouts from.  |
//+------------------------------------------------------------------+
#property strict

#include "Config.mqh"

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
