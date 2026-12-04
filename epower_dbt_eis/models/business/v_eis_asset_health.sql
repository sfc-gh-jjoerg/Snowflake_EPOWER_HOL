-- Asset health over the last 30 days
WITH window_start AS (
    SELECT DATEADD(DAY, -30, CURRENT_DATE()) AS d0
),
daily AS (
    SELECT ad.*, DATEDIFF(DAY, w.d0, ad.day) AS day_index
    FROM {{ ref('v_eis_asset_daily') }} ad, window_start w
    WHERE ad.day >= w.d0 AND ad.asset_type <> 'THERMAL_STORAGE'
),
agg AS (
    SELECT asset_id,
           COUNT(*) * 24 AS hours,
           SUM(fault_hours) AS fault_hours,
           ROUND(AVG(avg_efficiency_pct), 2) AS avg_efficiency_30d,
           ROUND(AVG(IFF(day_index >= 23, avg_efficiency_pct, NULL)), 2) AS avg_efficiency_last_7d,
           -- Only a clear, sustained trend counts (>= 20 days of data and R2 >= 0.5); random day-to-day noise is ignored
           IFF(REGR_COUNT(avg_efficiency_pct, day_index) >= 20 AND REGR_R2(avg_efficiency_pct, day_index) >= 0.5,
               REGR_SLOPE(avg_efficiency_pct, day_index), 0) AS efficiency_slope,
           SUM(warning_count) AS warnings_30d
    FROM daily
    GROUP BY asset_id
),
events AS (
    SELECT f.asset_id, COUNT(*) AS fault_events_30d, MODE(f.fault_code) AS top_fault_code
    FROM {{ ref('eis_fault_events') }} f, window_start w
    WHERE f.start_ts >= w.d0
    GROUP BY f.asset_id
),
wo AS (
    SELECT asset_id, COUNT_IF(status = 'OPEN') AS open_work_orders,
           MAX_BY(IFF(status = 'OPEN', description, NULL), IFF(status = 'OPEN', created_ts, NULL)) AS open_work_order_note
    FROM {{ ref('eis_work_orders') }} GROUP BY asset_id
),
scored AS (
    SELECT a.asset_id, a.site_id, a.asset_code, a.asset_type, a.model, a.nominal_efficiency_pct,
           ROUND(100 * (1 - g.fault_hours / g.hours), 2) AS availability_30d_pct,
           g.fault_hours AS fault_hours_30d,
           g.avg_efficiency_30d,
           g.avg_efficiency_last_7d,
           ROUND(g.efficiency_slope, 3) AS efficiency_trend_pp_per_day,
           COALESCE(e.fault_events_30d, 0) AS fault_events_30d,
           e.top_fault_code,
           g.warnings_30d,
           COALESCE(w.open_work_orders, 0) AS open_work_orders,
           w.open_work_order_note,
           -- slope normalised to CHP scale (heat pumps report COP x 100)
           COALESCE(g.efficiency_slope, 0) * 88 / a.nominal_efficiency_pct AS norm_slope
    FROM {{ ref('eis_assets') }} a
    JOIN agg g ON g.asset_id = a.asset_id
    LEFT JOIN events e ON e.asset_id = a.asset_id
    LEFT JOIN wo w ON w.asset_id = a.asset_id
)
SELECT s.* EXCLUDE (norm_slope),
       -- Days until a declining CHP falls below the typical 85 % efficiency guarantee
       CASE WHEN s.asset_type = 'CHP' AND s.efficiency_trend_pp_per_day < -0.02
            THEN GREATEST(0, ROUND((s.avg_efficiency_last_7d - 85) / -s.efficiency_trend_pp_per_day)) END AS days_until_below_85_pct,
       ROUND(GREATEST(0, LEAST(100,
             100 - (100 - s.availability_30d_pct) * 5
                 - GREATEST(0, -s.norm_slope) * 100
                 - s.fault_events_30d * 3
                 - s.warnings_30d * 0.5))) AS health_score,
       CASE WHEN health_score < 60 THEN 'CRITICAL' WHEN health_score < 80 THEN 'WARNING' ELSE 'GOOD' END AS health_status
FROM scored s
