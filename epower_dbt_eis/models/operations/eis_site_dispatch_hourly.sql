-- EIS_SITE_DISPATCH_HOURLY: heat demand, real day-ahead price, heat-led operation and EIS Flex heat pump schedule per site and hour
WITH params AS (
    SELECT hp_cop FROM {{ ref('eis_parameters') }}
),
hours AS (
    -- 60 full days (CET local time), ending yesterday 23:00
    SELECT DATEADD(HOUR, ROW_NUMBER() OVER (ORDER BY SEQ4()) - 1, DATEADD(DAY, -60, CURRENT_DATE())::TIMESTAMP_NTZ) AS ts
    FROM TABLE(GENERATOR(ROWCOUNT => 1440))
),
prices AS (
    -- Module 1 prices are 15-min intervals in UTC -> hourly averages in CET
    SELECT DATE_TRUNC('HOUR', CONVERT_TIMEZONE('UTC', 'Europe/Berlin', start_time)) AS ts,
           AVG(price_eur_mwh) AS price_eur_mwh
    FROM {{ source('epower_gold', 'mart_day_ahead_prices') }}
    GROUP BY 1
),
capacity AS (
    -- Available thermal capacity per site and hour (units in a fault event are unavailable)
    SELECT a.site_id, h.ts,
           SUM(IFF(a.asset_type = 'CHP'       AND f.event_id IS NULL, a.th_capacity_mw, 0)) AS chp_cap,
           SUM(IFF(a.asset_type = 'HEAT_PUMP' AND f.event_id IS NULL, a.th_capacity_mw, 0)) AS hp_cap
    FROM {{ ref('eis_assets') }} a
    CROSS JOIN hours h
    LEFT JOIN {{ ref('eis_fault_events') }} f
           ON f.asset_id = a.asset_id AND h.ts >= f.start_ts AND h.ts < f.end_ts
    WHERE a.asset_type IN ('CHP', 'HEAT_PUMP')
    GROUP BY a.site_id, h.ts
),
demand AS (
    -- Heat demand = peak x season x daily profile x noise (deterministic)
    SELECT s.site_id, s.flex_enabled, s.storage_capacity_mwh, h.ts,
           s.heat_demand_peak_mw
             * (0.55 + 0.35 * COS(2 * PI() * (DAYOFYEAR(h.ts) - 15) / 365))
             * CASE
                 WHEN s.site_type IN ('HOUSING', 'DISTRICT_HEATING')
                   THEN 0.65 + 0.35 * (EXP(-POWER(HOUR(h.ts) - 7, 2) / 4) + EXP(-POWER(HOUR(h.ts) - 19, 2) / 6))
                 WHEN s.site_type = 'HOSPITAL'
                   THEN 0.85 + IFF(HOUR(h.ts) BETWEEN 6 AND 20, 0.15, 0)
                 WHEN s.site_type = 'INDUSTRIAL_PARK'
                   THEN IFF(DAYOFWEEKISO(h.ts) <= 5, IFF(HOUR(h.ts) BETWEEN 6 AND 22, 1.0, 0.85), 0.65)
                 ELSE IFF(DAYOFWEEKISO(h.ts) <= 5 AND HOUR(h.ts) BETWEEN 7 AND 19, 1.0, 0.55)
               END
             * (0.93 + 0.14 * MOD(ABS(HASH(s.site_id, h.ts)), 1000) / 1000.0) AS heat_demand_mwh
    FROM {{ ref('eis_sites') }} s
    CROSS JOIN hours h
),
heat_led AS (
    -- Normal (heat-led) operation: heat pump as base load, then CHP, then boiler
    SELECT d.*,
           COALESCE(c.chp_cap, 0) AS chp_cap,
           COALESCE(c.hp_cap, 0) AS hp_cap,
           p.price_eur_mwh IS NOT NULL AS has_market_price,
           COALESCE(p.price_eur_mwh, AVG(p.price_eur_mwh) OVER (PARTITION BY d.site_id, d.ts::DATE)) AS price_eur_mwh,
           LEAST(d.heat_demand_mwh, COALESCE(c.hp_cap, 0)) AS hp_heat_normal,
           LEAST(d.heat_demand_mwh - LEAST(d.heat_demand_mwh, COALESCE(c.hp_cap, 0)), COALESCE(c.chp_cap, 0)) AS chp_heat
    FROM demand d
    LEFT JOIN capacity c ON c.site_id = d.site_id AND c.ts = d.ts
    LEFT JOIN prices p ON p.ts = d.ts
),
daily AS (
    SELECT hl.*,
           SUM(hl.hp_heat_normal) OVER (PARTITION BY hl.site_id, hl.ts::DATE) AS hp_heat_day,
           -- capacity of all cheaper hours of the same day (for "fill the cheapest hours first")
           COALESCE(SUM(hl.hp_cap) OVER (PARTITION BY hl.site_id, hl.ts::DATE ORDER BY hl.price_eur_mwh, hl.ts
                                         ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS hp_cap_cheaper_hours,
           RANK() OVER (PARTITION BY hl.site_id, hl.ts::DATE ORDER BY hl.price_eur_mwh) AS price_rank_in_day
    FROM heat_led hl
),
flex AS (
    SELECT dl.*,
           -- Heat pump at full load in the cheapest hours until the day's heat is produced
           LEAST(dl.hp_cap, GREATEST(0, dl.hp_heat_day - dl.hp_cap_cheaper_hours)) AS hp_heat_cheapest,
           -- Share of the day's heat pump heat that the storage can shift (85 % usable capacity)
           IFF(dl.hp_heat_day > 0, LEAST(1, dl.storage_capacity_mwh * 0.85 / dl.hp_heat_day), 0) AS shift_share
    FROM daily dl
),
flex_hp AS (
    SELECT f.*,
           (1 - f.shift_share) * f.hp_heat_normal + f.shift_share * f.hp_heat_cheapest AS hp_heat_flex
    FROM flex f
),
storage AS (
    SELECT fh.*,
           fh.hp_heat_flex - fh.hp_heat_normal AS storage_flow,      -- > 0 charge, < 0 discharge
           SUM(fh.hp_heat_flex - fh.hp_heat_normal) OVER (PARTITION BY fh.site_id, fh.ts::DATE ORDER BY fh.ts) AS storage_level
    FROM flex_hp fh
)
SELECT
    st.ts,
    st.ts::DATE AS day,
    st.site_id,
    st.flex_enabled,
    IFF(st.flex_enabled, 'EIS_FLEX', 'HEAT_LED') AS operating_mode,
    ROUND(st.price_eur_mwh, 2) AS price_eur_mwh,
    st.has_market_price,
    st.price_rank_in_day,
    ROUND(st.heat_demand_mwh, 3) AS heat_demand_mwh,
    st.chp_cap AS chp_capacity_avail_mw,
    st.hp_cap AS hp_capacity_avail_mw,
    -- CHP and boiler: identical in both modes
    ROUND(st.chp_heat, 3) AS chp_heat_mwh,
    ROUND(st.heat_demand_mwh - st.chp_heat - st.hp_heat_normal, 3) AS boiler_heat_mwh,
    -- Heat pump: normal vs. EIS Flex
    ROUND(st.hp_heat_normal, 3) AS hp_heat_normal_mwh,
    ROUND(st.hp_heat_flex, 3) AS hp_heat_flex_mwh,
    ROUND(st.storage_flow, 3) AS flex_storage_flow_mwh,
    -- Storage state of charge: starts the day so that its lowest point is 10 %
    ROUND(10 + 100 * (st.storage_level - LEAST(0, MIN(st.storage_level) OVER (PARTITION BY st.site_id, st.ts::DATE)))
               / NULLIF(st.storage_capacity_mwh, 0), 1) AS flex_storage_soc_pct,
    -- Electricity cost of the heat pump
    ROUND(st.hp_heat_normal / p.hp_cop * st.price_eur_mwh, 2) AS hp_cost_normal_eur,
    ROUND(st.hp_heat_flex / p.hp_cop * st.price_eur_mwh, 2) AS hp_cost_flex_eur,
    ROUND(hp_cost_normal_eur - hp_cost_flex_eur, 2) AS flex_margin_eur,
    -- Actual operation: EIS Flex on enrolled sites, heat-led everywhere else
    IFF(st.flex_enabled, hp_heat_flex_mwh, hp_heat_normal_mwh) AS actual_hp_heat_mwh,
    IFF(st.flex_enabled, flex_storage_flow_mwh, 0) AS actual_storage_flow_mwh,
    IFF(st.flex_enabled, flex_storage_soc_pct, 50) AS actual_storage_soc_pct,
    IFF(st.flex_enabled, hp_cost_flex_eur, hp_cost_normal_eur) AS actual_hp_cost_eur
FROM storage st
CROSS JOIN params p
