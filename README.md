# GoldRangeBreakout — EA para MetaTrader 5 (XAUUSD)

Expert Advisor en MQL5 que analiza el mercado del oro, detecta rangos, entra en la rotura de
esos rangos con un lotaje fijo (0.01 por defecto), coloca SL y TP automáticamente y gestiona la
operación sola: mueve el SL a **breakeven**, aplica **trailing stop** y opcionalmente cierra una
parte de la posición.

> **Aviso**: operar con apalancamiento implica riesgo de pérdida. Este código se entrega tal cual,
> sin garantía de rentabilidad. Pruébalo primero en el Probador de Estrategias y en cuenta demo.

---

## 1. Cómo funciona

Cada vez que cierra una vela del timeframe de trabajo el EA ejecuta este ciclo:

```
1. Refresca contadores del día (P/L, nº de operaciones) y rearma el setup si cambió el día.
2. Gestiona lo que ya está abierto  -> breakeven / trailing / cierre parcial  (esto en cada tick).
3. Mide el rango de referencia:
      RANGE_SESSION       -> máximo y mínimo de una ventana horaria fija (ej. 00:00–07:00)
      RANGE_CONSOLIDATION -> máximo y mínimo de las últimas N velas cerradas
4. Valida el rango: ancho mínimo, ancho máximo y ancho máximo en múltiplos de ATR.
5. Comprueba filtros: spread, ATR mínimo/máximo, ventana horaria, día de la semana.
6. Comprueba riesgo: nº de posiciones, operaciones por día, pérdida diaria máxima, cooldown.
7. Busca señal:
      ENTRY_BREAKOUT  -> compra si el precio rompe por encima del rango + buffer
                         vende  si el precio rompe por debajo del rango - buffer
      ENTRY_REVERSION -> lo contrario (opera a favor del rango, no de la rotura)
8. Envía la orden a mercado con SL y TP ya calculados y normalizados al broker.
```

El SL y el TP nunca se envían más cerca del precio que el `SYMBOL_TRADE_STOPS_LEVEL` del broker,
y todos los precios se redondean al `tick size` para que el servidor no rechace la orden.

### Gestión de la operación

| Mecanismo      | Qué hace                                                                    |
| -------------- | --------------------------------------------------------------------------- |
| Breakeven      | Al alcanzar `InpBreakevenTriggerPts` de beneficio, mueve el SL a la entrada más `InpBreakevenLockPts`. |
| Trailing stop  | A partir de `InpTrailStartPts` arrastra el SL a `InpTrailDistancePts` del precio, con paso mínimo `InpTrailStepPts`. |
| Cierre parcial | Al alcanzar `InpPartialTriggerPts` cierra `InpPartialPercent` % del volumen (requiere volumen > 1 step). |

El SL solo se mueve a favor de la posición: nunca se aleja del precio ni se afloja.

---

## 2. Instalación

### Opción A (recomendada, un solo archivo)

Si al compilar ves muchos errores tipo `'settings' - unexpected token, probably type is missing?`
es porque faltan los `.mqh` en `MQL5/Include/GoldRangeBreakout/`. Para evitarlo usa la versión
autocontenida, que ya lleva todos los módulos dentro:

1. **Archivo → Abrir carpeta de datos** en MetaTrader 5.
2. Copia `MQL5/Experts/GoldRangeBreakout/GoldRangeBreakout_SingleFile.mq5` a
   `MQL5/Experts/GoldRangeBreakout/` del terminal (no necesita includes propios).
3. Ábrelo en MetaEditor y pulsa **Compilar** (F7): 0 errores, 0 warnings.
4. Refresca el Navegador y arrastra el EA a un gráfico de **XAUUSD** M15, con **Algo Trading** activo.

Es el mismo código que la versión modular; solo cambia el empaquetado.

### Opción B (versión modular)

1. En MetaTrader 5: **Archivo → Abrir carpeta de datos**.
2. Copia el contenido de este repositorio dentro de la carpeta `MQL5` del terminal:
   - `MQL5/Experts/GoldRangeBreakout/GoldRangeBreakout.mq5` → `MQL5/Experts/GoldRangeBreakout/`
   - `MQL5/Include/GoldRangeBreakout/*.mqh` → `MQL5/Include/GoldRangeBreakout/`
3. Abre MetaEditor, abre `GoldRangeBreakout.mq5` y pulsa **Compilar** (F7). Debe compilar sin errores.
4. En el terminal, refresca el Navegador y arrastra el EA a un gráfico de **XAUUSD**, timeframe M15.
5. Activa **Algo Trading** en la barra de herramientas y, en la pestaña *Común* del EA,
   marca *Permitir el trading algorítmico*.

Estructura del repositorio:

```
MQL5/
├── Experts/GoldRangeBreakout/
│   ├── GoldRangeBreakout.mq5             Punto de entrada (OnInit/OnTick), usa los includes
│   └── GoldRangeBreakout_SingleFile.mq5  Misma lógica en un único archivo (sin includes)
└── Include/GoldRangeBreakout/
    ├── Config.mqh           Enums, structs de configuración y helpers del símbolo
    ├── RangeDetector.mqh    Medición y validación del rango
    ├── MarketFilters.mqh    Spread, ATR, ventana horaria, días
    ├── RiskManager.mqh      Límites diarios, contador de operaciones, cooldown
    ├── TradeExecutor.mqh    Cálculo de SL/TP y envío/modificación de órdenes
    └── PositionManager.mqh  Breakeven, trailing y cierre parcial
```

---

## 3. Parámetros

Todos los valores en "puntos". En XAUUSD con 2 decimales, **1 punto = 0.01 USD**, así que
100 puntos = 1.00 USD de oro. Si tu broker cotiza el oro con 3 decimales, multiplica por 10.

### General
| Input | Def. | Descripción |
| --- | --- | --- |
| `InpMagicNumber` | 20250827 | Identificador de las órdenes del EA. Único por gráfico. |
| `InpTimeframe` | M15 | Timeframe de trabajo (medición del rango y evaluación de señales). |
| `InpDeviationPoints` | 30 | Slippage máximo permitido. |
| `InpShowPanel` | true | Dibuja el panel de estado y las líneas del rango. |

### Detección del rango
| Input | Def. | Descripción |
| --- | --- | --- |
| `InpRangeSource` | RANGE_SESSION | Ventana horaria fija o últimas N velas. |
| `InpSessionStartHour/Minute` | 00:00 | Inicio de la ventana (hora del servidor). |
| `InpSessionEndHour/Minute` | 07:00 | Fin de la ventana (sesión asiática típica). |
| `InpConsolidationBars` | 20 | Velas medidas en modo consolidación. |
| `InpMinRangePoints` | 800 | Descarta rangos demasiado estrechos (ruido). |
| `InpMaxRangePoints` | 6000 | Descarta rangos demasiado amplios. |
| `InpMaxRangeAtr` | 3.0 | Descarta rangos que superen N × ATR. |

### Entradas
| Input | Def. | Descripción |
| --- | --- | --- |
| `InpEntryMode` | ENTRY_BREAKOUT | Rotura o reversión a la media. |
| `InpBreakoutBufferPts` | 100 | Cuánto debe superar el precio el borde del rango. |
| `InpRequireCloseBeyond` | true | Exige cierre de vela más allá del nivel (menos falsas roturas). |
| `InpOneTradePerSide` | true | Una sola operación por lado y por día. |

### Lotaje y riesgo
| Input | Def. | Descripción |
| --- | --- | --- |
| `InpLots` | 0.01 | Lotaje fijo. Se ajusta al mínimo/step del broker. |
| `InpMaxPositions` | 1 | Posiciones simultáneas del EA. |
| `InpMaxTradesPerDay` | 4 | Límite de operaciones diarias (0 = sin límite). |
| `InpMaxDailyLossPct` | 3.0 | Deja de operar tras perder ese % del equity del día. |
| `InpMaxDailyLossMoney` | 0 | Igual, pero en divisa de la cuenta. |
| `InpMaxDailyProfitMoney` | 0 | Deja de operar al alcanzar ese beneficio. |
| `InpCooldownBars` | 2 | Velas de espera después de una operación perdedora. |

### SL / TP
| Input | Def. | Descripción |
| --- | --- | --- |
| `InpSlMode` | SL_ATR | `SL_RANGE_OPPOSITE`, `SL_ATR` o `SL_FIXED_POINTS`. |
| `InpSlAtrMultiplier` | 1.5 | SL = 1.5 × ATR. |
| `InpSlMinPoints` | 500 | Distancia mínima del SL. |
| `InpTpMode` | TP_RISK_REWARD | `TP_RANGE_MULTIPLE`, `TP_RISK_REWARD`, `TP_ATR`, `TP_FIXED_POINTS`. |
| `InpTpRiskReward` | 2.0 | TP = 2 × distancia del SL (ratio 1:2). |

### Filtros
| Input | Def. | Descripción |
| --- | --- | --- |
| `InpMaxSpreadPoints` | 350 | No abre si el spread es mayor (el oro se amplía en noticias). |
| `InpMinAtrPoints` | 300 | No abre si el mercado está demasiado plano. |
| `InpUseTradeWindow` | true | Limita las entradas a `InpTradeStartHour`–`InpTradeEndHour`. |
| `InpCloseAllHour` | -1 | Hora a la que cierra todo (-1 = mantiene overnight). |

---

## 4. Backtest recomendado

1. **Ver → Probador de estrategias**, símbolo `XAUUSD`, periodo M15, modelo
   **Todos los ticks** o *Ticks reales* si tu broker los ofrece.
2. Empieza con 6–12 meses y los valores por defecto. Revisa: nº de operaciones, drawdown,
   profit factor y, sobre todo, que el EA respete los límites diarios.
3. Ajusta por orden de impacto: `InpRangeSource` y la ventana de sesión → `InpBreakoutBufferPts`
   → `InpSlMode`/`InpTpMode` → gestión (breakeven/trailing).
4. Comprueba la hora del servidor de tu broker (`TimeCurrent()` en el gráfico): las horas de
   sesión son **hora del servidor**, no local.

Antes de operar en real: al menos 2–4 semanas en demo con la misma configuración.

---

## 5. Notas de implementación

- Las señales se evalúan **una vez por vela cerrada**; la gestión de la posición corre en cada tick.
- El EA solo toca posiciones con su propio `InpMagicNumber` y su propio símbolo, así que puede
  convivir con otros EAs o con operaciones manuales.
- El contador de pérdida diaria usa el histórico de deals del día (realizado) más el flotante.
- El cierre parcial requiere que el volumen se pueda dividir respetando el `volume step` del
  broker: con 0.01 lotes **no** es posible, por eso viene desactivado por defecto.
