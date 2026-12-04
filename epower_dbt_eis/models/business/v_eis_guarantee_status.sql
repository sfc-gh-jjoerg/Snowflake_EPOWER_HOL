-- Guarantee status per contract: actual (rolling 30 days) vs. guaranteed, and EUR penalty exposure
WITH units AS (
    SELECT c.contract_id, h.asset_id, h.asset_type, h.availability_30d_pct, h.avg_efficiency_30d,
           GREATEST(0, c.guaranteed_availability_pct - h.availability_30d_pct) AS unit_gap
    FROM {{ ref('eis_contracts') }} c
    JOIN {{ ref('v_eis_asset_health') }} h
      ON h.site_id = c.site_id
     AND (h.asset_type = 'CHP' OR (c.availability_scope = 'CHP_HP' AND h.asset_type = 'HEAT_PUMP'))
),
avail AS (
    SELECT contract_id,
           MIN(availability_30d_pct) AS min_unit_availability_pct,
           ROUND(AVG(availability_30d_pct), 2) AS avg_unit_availability_pct,
           MIN_BY(asset_id, availability_30d_pct) AS worst_unit,
           SUM(CEIL(unit_gap)) AS sum_unit_gap_points
    FROM units GROUP BY contract_id
),
eff AS (
    SELECT c.contract_id, ROUND(AVG(h.avg_efficiency_30d), 2) AS actual_efficiency_pct
    FROM {{ ref('eis_contracts') }} c
    JOIN {{ ref('v_eis_asset_health') }} h
      ON h.site_id = c.site_id AND h.asset_type = c.efficiency_scope
    GROUP BY c.contract_id
),
calc AS (
    SELECT c.contract_id, c.site_id, s.site_name, s.customer_name, c.contract_type,
           c.guaranteed_availability_pct, c.availability_basis,
           CASE c.availability_basis
               WHEN 'PER_UNIT' THEN a.min_unit_availability_pct
               WHEN 'AVERAGE'  THEN a.avg_unit_availability_pct
               ELSE 100 END AS actual_availability_pct,
           a.worst_unit,
           c.guaranteed_efficiency_pct, c.efficiency_scope,
           e.actual_efficiency_pct,
           c.penalty_availability_eur_per_pt, c.penalty_efficiency_eur_per_pt,
           CASE c.availability_basis
               WHEN 'PER_UNIT' THEN a.sum_unit_gap_points
               WHEN 'AVERAGE'  THEN CEIL(GREATEST(0, c.guaranteed_availability_pct - a.avg_unit_availability_pct))
               ELSE 0 END AS availability_gap_points,
           CEIL(GREATEST(0, c.guaranteed_efficiency_pct - COALESCE(e.actual_efficiency_pct, c.guaranteed_efficiency_pct))) AS efficiency_gap_points,
           c.annual_fee_eur, c.terms_source
    FROM {{ ref('eis_contracts') }} c
    JOIN {{ ref('eis_sites') }} s ON s.site_id = c.site_id
    LEFT JOIN avail a ON a.contract_id = c.contract_id
    LEFT JOIN eff e ON e.contract_id = c.contract_id
)
SELECT calc.*,
       ROUND(actual_availability_pct - guaranteed_availability_pct, 2) AS availability_headroom_pts,
       ROUND(actual_efficiency_pct - guaranteed_efficiency_pct, 2) AS efficiency_headroom_pts,
       availability_gap_points * penalty_availability_eur_per_pt AS availability_penalty_exposure_eur,
       efficiency_gap_points * penalty_efficiency_eur_per_pt AS efficiency_penalty_exposure_eur,
       availability_penalty_exposure_eur + efficiency_penalty_exposure_eur AS total_penalty_exposure_eur,
       CASE WHEN availability_headroom_pts < 0 OR efficiency_headroom_pts < 0 THEN 'AT_RISK'
            WHEN (availability_basis <> 'SUPPLY' AND availability_headroom_pts < 1.0)
              OR COALESCE(efficiency_headroom_pts, 99) < 1.0 THEN 'WATCH'
            ELSE 'OK' END AS guarantee_status,
       'Rolling 30 days' AS measurement_window
FROM calc
