//+------------------------------------------------------------------+
//|                                               PositionManager.mqh |
//|   Breakeven, trailing stop and partial close for open positions.   |
//+------------------------------------------------------------------+
#property strict

#include "Config.mqh"
#include "TradeExecutor.mqh"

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
