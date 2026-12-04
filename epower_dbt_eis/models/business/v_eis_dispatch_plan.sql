-- Next-day heat pump schedule for EIS Flex sites, based on the latest available day-ahead prices.
-- The daily Module 1 task loads tomorrow's prices at ~17:00 CET; before that, the plan uses the latest available day.
-- Same rule as in eis_site_dispatch_hourly: produce the expected heat pump heat in the cheapest hours, storage bridges the rest.
WITH params AS (
    SELECT hp_cop FROM {{ ref('eis_parameters') }}
),
prices AS (
    SELECT DATE_TRUNC('HOUR', CONVERT_TIMEZONE('UTC', 'Europe/Berlin', start_time)) AS ts,
           AVG(price_eur_mwh) AS price_eur_mwh
    FROM {{ source('epower_gold', 'mart_day_ahead_prices') }}
    GROUP BY 1
),
plan_day AS (
    SELECT COALESCE(MIN(IFF(ts::DATE > CURRENT_DATE(), ts::DATE, NULL)), MAX(ts::DATE)) AS plan_date
    FROM prices
),
hp_capacity AS (
    SELECT site_id, SUM(th_capacity_mw) AS hp_cap
    FROM {{ ref('eis_assets') }} WHERE asset_type = 'HEAT_PUMP' GROUP BY site_id
),
expected AS (
    -- Forecast = average of the same hour over the last 7 days
    SELECT site_id, HOUR(ts) AS hour_of_day,
           AVG(heat_demand_mwh) AS heat_demand_mwh,
           AVG(hp_heat_normal_mwh) AS hp_heat_normal_mwh
    FROM {{ ref('eis_site_dispatch_hourly') }}
    WHERE ts >= DATEADD(DAY, -7, CURRENT_DATE())
    GROUP BY 1, 2
),
plan AS (
    SELECT pd.plan_date, p.ts, s.site_id, s.site_name, s.storage_capacity_mwh, c.hp_cap,
           p.price_eur_mwh, e.heat_demand_mwh, e.hp_heat_normal_mwh,
           RANK() OVER (PARTITION BY s.site_id ORDER BY p.price_eur_mwh) AS price_rank_in_day,
           SUM(e.hp_heat_normal_mwh) OVER (PARTITION BY s.site_id) AS hp_heat_day,
           COALESCE(SUM(c.hp_cap) OVER (PARTITION BY s.site_id ORDER BY p.price_eur_mwh, p.ts
                                        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS hp_cap_cheaper_hours
    FROM prices p
    JOIN plan_day pd ON p.ts::DATE = pd.plan_date
    JOIN {{ ref('eis_sites') }} s ON s.flex_enabled
    JOIN hp_capacity c ON c.site_id = s.site_id
    JOIN expected e ON e.site_id = s.site_id AND e.hour_of_day = HOUR(p.ts)
),
schedule AS (
    SELECT pl.*,
           IFF(pl.hp_heat_day > 0, LEAST(1, pl.storage_capacity_mwh * 0.85 / pl.hp_heat_day), 0) AS shift_share,
           LEAST(pl.hp_cap, GREATEST(0, pl.hp_heat_day - pl.hp_cap_cheaper_hours)) AS hp_heat_cheapest
    FROM plan pl
),
planned AS (
    SELECT sc.*,
           (1 - sc.shift_share) * sc.hp_heat_normal_mwh + sc.shift_share * sc.hp_heat_cheapest AS planned_hp_heat
    FROM schedule sc
),
with_storage AS (
    SELECT pd.*,
           pd.planned_hp_heat - pd.hp_heat_normal_mwh AS storage_flow,
           SUM(pd.planned_hp_heat - pd.hp_heat_normal_mwh) OVER (PARTITION BY pd.site_id ORDER BY pd.ts) AS storage_level
    FROM planned pd
)
SELECT w.plan_date,
       w.plan_date > CURRENT_DATE() AS is_next_day,
       w.ts AS plan_hour,
       HOUR(w.ts) AS hour_of_day,
       w.site_id,
       w.site_name,
       ROUND(w.price_eur_mwh, 2) AS price_eur_mwh,
       w.price_rank_in_day,
       w.planned_hp_heat > 0.01 AS heat_pump_on,
       ROUND(w.heat_demand_mwh, 2) AS expected_heat_demand_mwh,
       ROUND(w.hp_heat_normal_mwh, 2) AS normal_hp_heat_mwh,
       ROUND(w.planned_hp_heat, 2) AS planned_hp_heat_mwh,
       CASE WHEN w.storage_flow > 0.01 THEN 'CHARGE' WHEN w.storage_flow < -0.01 THEN 'DISCHARGE' ELSE 'HOLD' END AS storage_action,
       ROUND(w.storage_flow, 2) AS storage_flow_mwh,
       ROUND(10 + 100 * (w.storage_level - LEAST(0, MIN(w.storage_level) OVER (PARTITION BY w.site_id)))
                  / NULLIF(w.storage_capacity_mwh, 0), 1) AS expected_storage_soc_pct,
       ROUND(w.hp_heat_normal_mwh / p.hp_cop * w.price_eur_mwh, 2) AS normal_hp_cost_eur,
       ROUND(w.planned_hp_heat / p.hp_cop * w.price_eur_mwh, 2) AS planned_hp_cost_eur,
       ROUND(normal_hp_cost_eur - planned_hp_cost_eur, 2) AS expected_margin_eur
FROM with_storage w
CROSS JOIN params p
