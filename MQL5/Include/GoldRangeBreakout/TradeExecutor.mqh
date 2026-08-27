//+------------------------------------------------------------------+
//|                                                 TradeExecutor.mqh |
//|   Order placement, SL/TP computation and position bookkeeping.     |
//+------------------------------------------------------------------+
#property strict

#include <Trade/Trade.mqh>
#include "Config.mqh"
#include "RangeDetector.mqh"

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
