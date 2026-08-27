//+------------------------------------------------------------------+
//|                                                  RiskManager.mqh |
//|   Daily loss/profit limits, trade counting and loss cooldown.     |
//+------------------------------------------------------------------+
#property strict

#include "Config.mqh"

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
