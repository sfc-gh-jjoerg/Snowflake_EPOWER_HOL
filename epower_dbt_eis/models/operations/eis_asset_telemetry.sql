-- EIS_ASSET_TELEMETRY: hourly readings per asset (~600 assets x 1,440 hours)
WITH econ AS (
    SELECT chp_el_eff, chp_th_eff, hp_cop FROM {{ ref('eis_parameters') }}
),
assets AS (
    SELECT a.*,
           SUM(IFF(a.asset_type = 'BOILER', a.th_capacity_mw, 0)) OVER (PARTITION BY a.site_id) AS site_boiler_cap
    FROM {{ ref('eis_assets') }} a
),
base AS (
    SELECT d.ts, d.day, a.asset_id, a.site_id, a.asset_type, a.th_capacity_mw, a.nominal_efficiency_pct,
           d.operating_mode,
           f.fault_code AS trip_code,
           f.event_id IS NOT NULL AS is_fault,
           MOD(ABS(HASH(a.asset_id, d.ts)), 1000) / 1000.0 AS u,
           CASE a.asset_type
               WHEN 'CHP'       THEN d.chp_heat_mwh * a.th_capacity_mw / NULLIF(d.chp_capacity_avail_mw, 0)
               WHEN 'HEAT_PUMP' THEN d.actual_hp_heat_mwh * a.th_capacity_mw / NULLIF(d.hp_capacity_avail_mw, 0)
               WHEN 'BOILER'    THEN d.boiler_heat_mwh * a.th_capacity_mw / NULLIF(a.site_boiler_cap, 0)
               ELSE GREATEST(-d.actual_storage_flow_mwh, 0)          -- storage: heat discharged to the network
           END AS heat_share,
           GREATEST(d.actual_storage_flow_mwh, 0) AS storage_charge,
           d.actual_storage_soc_pct
    FROM {{ ref('eis_site_dispatch_hourly') }} d
    JOIN assets a ON a.site_id = d.site_id
    LEFT JOIN {{ ref('eis_fault_events') }} f
           ON f.asset_id = a.asset_id AND d.ts >= f.start_ts AND d.ts < f.end_ts
),
readings AS (
    SELECT b.*,
           IFF(b.is_fault, 0, COALESCE(b.heat_share, 0)) AS heat_output,
           CASE b.asset_type
               WHEN 'CHP' THEN 86.8 + 1.6 * b.u
                    -- planted degradation: S001-CHP-2 loses ~0.15 pp per day over the last 30 days
                    - IFF(b.asset_id = 'S001-CHP-2', 0.15 * GREATEST(0, DATEDIFF(DAY, DATEADD(DAY, -30, CURRENT_DATE()), b.ts)), 0)
               WHEN 'HEAT_PUMP' THEN 300 + 40 * b.u
               WHEN 'BOILER' THEN 91 + 2 * b.u
           END AS efficiency
    FROM base b
)
SELECT
    r.ts,
    r.day,
    r.asset_id,
    r.site_id,
    r.asset_type,
    CASE WHEN r.is_fault THEN 'FAULT'
         WHEN r.asset_type = 'THERMAL_STORAGE' THEN IFF(r.heat_output > 0.001 OR r.storage_charge > 0.001, 'ACTIVE', 'STANDBY')
         WHEN r.heat_output > 0.001 THEN 'RUNNING'
         ELSE 'STANDBY' END AS status,
    r.operating_mode,
    ROUND(r.heat_output, 3) AS heat_output_mwh,
    ROUND(IFF(r.asset_type = 'CHP', r.heat_output * e.chp_el_eff / e.chp_th_eff, 0), 3) AS el_output_mwh,
    ROUND(IFF(r.asset_type = 'HEAT_PUMP', r.heat_output / (r.efficiency / 100), 0), 3) AS el_consumption_mwh,
    ROUND(CASE r.asset_type
              WHEN 'CHP' THEN r.heat_output / e.chp_th_eff * (88 / r.efficiency)
              WHEN 'BOILER' THEN r.heat_output / (r.efficiency / 100)
              ELSE 0 END, 3) AS gas_consumption_mwh,
    IFF(r.heat_output > 0.001 AND r.asset_type <> 'THERMAL_STORAGE', ROUND(r.efficiency, 2), NULL) AS efficiency_pct,
    IFF(r.asset_type = 'THERMAL_STORAGE', r.actual_storage_soc_pct, NULL) AS storage_soc_pct,
    CASE WHEN r.is_fault THEN r.trip_code
         -- F-217 warnings while the fouled heat exchanger runs below 85 % efficiency
         WHEN r.asset_id = 'S001-CHP-2' AND r.heat_output > 0.001 AND r.efficiency < 85 AND r.u < 0.06 THEN 'F-217'
    END AS fault_code,
    CASE WHEN r.is_fault THEN 'TRIP'
         WHEN r.asset_id = 'S001-CHP-2' AND r.heat_output > 0.001 AND r.efficiency < 85 AND r.u < 0.06 THEN 'WARNING'
    END AS alarm_level
FROM readings r
CROSS JOIN econ e
