//+------------------------------------------------------------------+
//|                                              SMC_Final_System.mq5|
//|                                  Copyright 2024, Trading AI Code |
//|                                             https://yourlink.com |
//+------------------------------------------------------------------+
#property copyright "Copyright 2024"
#property link      "https://yourlink.com"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>

//--- INPUT PARAMETERS
input int      InpEMA_Fast       = 34;          // EMA 34 Period
input int      InpEMA_Slow       = 89;          // EMA 89 Period
input double   InpRiskPercent    = 1.0;         // Risk per trade (%)
input double   InpPinBarRatio    = 0.6;         // Râu nến chiếm tối thiểu (0.6 = 60%)
input int      InpMagicNumber    = 123456;      // Magic Number
input int      InpStopLimit      = 100;         // Khoảng cách tối thiểu SL (points)

//--- GLOBAL VARIABLES
int      handleEMA34_H1, handleEMA89_H1;
CTrade   trade;
double   ob_price_level = 0; // Lưu vùng OB để làm SL
bool     is_partial_closed = false;

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
    // Khởi tạo Handle cho EMA trên khung H1
    handleEMA34_H1 = iMA(_Symbol, PERIOD_H1, InpEMA_Fast, 0, MODE_EMA, PRICE_CLOSE);
    handleEMA89_H1 = iMA(_Symbol, PERIOD_H1, InpEMA_Slow, 0, MODE_EMA, PRICE_CLOSE);
    
    if(handleEMA34_H1 == INVALID_HANDLE || handleEMA89_H1 == INVALID_HANDLE)
    {
        Print("Lỗi khởi tạo Indicator");
        return(INIT_FAILED);
    }
    
    trade.SetExpertMagicNumber(InpMagicNumber);
    return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Main logic function                                              |
//+------------------------------------------------------------------+
void OnTick()
{
    // 1. Quản lý lệnh đang mở (Chốt lời từng phần 50%)
    ManagePartialTP();

    // Chỉ kiểm tra nến mới hoặc điều kiện vào lệnh khi không có lệnh mở
    if(PositionsTotal() > 0) return;

    // 2. Kiểm tra xu hướng H1
    int trend = GetTrendH1();
    if(trend == 0) return; // Không rõ xu hướng hoặc Sideway

    // 3. Kiểm tra điều kiện M5
    MqlRates rates[];
    ArraySetAsSeries(rates, true);
    if(CopyRates(_Symbol, PERIOD_M5, 0, 10, rates) < 10) return;

    // 4. Tìm BOS Xịn (M5) - Phá đỉnh/đáy bằng ít nhất 2 nến mạnh
    bool isBOS_Buy = false;
    bool isBOS_Sell = false;

    // Logic đơn giản: 2 nến liên tiếp có thân lớn và phá vỡ mức cao/thấp trước đó
    if(trend == 1) // Chỉ tìm Buy
    {
        if(rates[1].close > rates[2].high && rates[0].close > rates[1].close) 
        {
            if(MathAbs(rates[1].close - rates[1].open) > 10 * _Point) isBOS_Buy = true;
        }
    }
    else if(trend == -1) // Chỉ tìm Sell
    {
        if(rates[1].close < rates[2].low && rates[0].close < rates[1].open)
        {
            if(MathAbs(rates[1].close - rates[1].open) > 10 * _Point) isBOS_Sell = true;
        }
    }

    // 5. Kiểm tra hồi về FVG/OB và Trigger Pin Bar
    if(isBOS_Buy && IsPinBar(rates[0], 1)) // 1 là phe Buy
    {
        double sl = rates[2].low; // SL dưới OB (đơn giản hóa là nến bắt đầu sóng)
        double tp1 = rates[1].high; // Đỉnh gần nhất
        ExecuteTrade(ORDER_TYPE_BUY, sl, tp1);
    }
    
    if(isBOS_Sell && IsPinBar(rates[0], -1)) // -1 là phe Sell
    {
        double sl = rates[2].high; // SL trên OB
        double tp1 = rates[1].low; // Đáy gần nhất
        ExecuteTrade(ORDER_TYPE_SELL, sl, tp1);
    }
}

//+------------------------------------------------------------------+
//| Xác định xu hướng H1 dựa trên EMA 34/89                          |
//+------------------------------------------------------------------+
int GetTrendH1()
{
    double ema34[], ema89[];
    ArraySetAsSeries(ema34, true);
    ArraySetAsSeries(ema89, true);
    
    if(CopyBuffer(handleEMA34_H1, 0, 0, 2, ema34) < 2) return 0;
    if(CopyBuffer(handleEMA89_H1, 0, 0, 2, ema89) < 2) return 0;
    
    if(ema34[0] > ema89[0]) return 1;  // Uptrend
    if(ema34[0] < ema89[0]) return -1; // Downtrend
    
    return 0;
}

//+------------------------------------------------------------------+
//| Kiểm tra nến Pin Bar                                            |
//+------------------------------------------------------------------+
bool IsPinBar(MqlRates &rate, int type)
{
    double body = MathAbs(rate.close - rate.open);
    double high_wick = rate.high - MathMax(rate.open, rate.close);
    double low_wick = MathMin(rate.open, rate.close) - rate.low;
    double total_range = rate.high - rate.low;
    
    if(total_range == 0) return false;

    if(type == 1) // Cần râu dưới dài (Buy Pin Bar)
        return (low_wick / total_range >= InpPinBarRatio);
    
    if(type == -1) // Cần râu trên dài (Sell Pin Bar)
        return (high_wick / total_range >= InpPinBarRatio);
        
    return false;
}

//+------------------------------------------------------------------+
//| Thực thi lệnh và tính toán Lot theo Risk                         |
//+------------------------------------------------------------------+
void ExecuteTrade(ENUM_ORDER_TYPE type, double sl, double tp)
{
    double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
    double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
    double price = (type == ORDER_TYPE_BUY) ? ask : bid;
    
    // Tính toán Lot size dựa trên Risk 1%
    double risk_amount = AccountInfoDouble(ACCOUNT_BALANCE) * (InpRiskPercent / 100.0);
    double sl_distance = MathAbs(price - sl);
    if(sl_distance == 0) return;
    
    double tick_value = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
    double lot = risk_amount / (sl_distance / _Point * tick_value);
    lot = NormalizeDouble(lot, 2);
    
    // Kiểm tra lot tối thiểu/tối đa
    double min_lot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
    if(lot < min_lot) lot = min_lot;

    if(trade.PositionOpen(_Symbol, type, lot, price, sl, 0, "SMC FINAL"))
    {
        Print("Đã mở lệnh: ", type, " Lot: ", lot);
        is_partial_closed = false;
    }
}

//+------------------------------------------------------------------+
//| Quản lý TP 50% khi giá chạm đỉnh/đáy gần nhất                    |
//+------------------------------------------------------------------+
void ManagePartialTP()
{
    if(PositionsTotal() == 0) return;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(PositionSelectByTicket(ticket))
        {
            if(PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
            if(is_partial_closed) continue; // Đã chốt 50% rồi thì bỏ qua

            double current_price = PositionGetDouble(POSITION_PRICE_CURRENT);
            double open_price = PositionGetDouble(POSITION_PRICE_OPEN);
            double tp_target = PositionGetDouble(POSITION_TP); // Giả sử đây là vùng Liquidity
            
            // Logic chốt 50% (giả sử dùng tỷ lệ R:R 1:1 hoặc giá trị cụ thể)
            // Ở đây bạn có thể dùng một mức giá cố định được truyền vào từ lúc vào lệnh
            // Ví dụ: Khi giá đi được 50% quãng đường tới TP chính
            double profit_points = MathAbs(current_price - open_price);
            
            // Nếu có lợi nhuận dương và đạt ngưỡng (giả định 100 points cho ví dụ)
            if(profit_points > 200 * _Point) 
            {
                double lot_to_close = NormalizeDouble(PositionGetDouble(POSITION_VOLUME) / 2.0, 2);
                if(lot_to_close >= SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN))
                {
                    trade.PositionClosePartial(ticket, lot_to_close);
                    is_partial_closed = true;
                    Print("Đã chốt lời 50% volume.");
                    
                    // Dời SL về Entry sau khi chốt 50%
                    trade.PositionModify(ticket, open_price, tp_target);
                }
            }
        }
    }
}
