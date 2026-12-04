-- EIS Flex margin per site and day: realised on Flex sites, missed on baseline sites
SELECT d.day,
       d.site_id,
       s.site_name,
       s.site_type,
       s.city,
       d.flex_enabled,
       IFF(d.flex_enabled, 'EIS_FLEX', 'BASELINE') AS program_status,
       ROUND(SUM(d.heat_demand_mwh), 2) AS heat_demand_mwh,
       ROUND(SUM(d.hp_heat_normal_mwh), 2) AS hp_heat_mwh,
       -- Average power price the heat pump paid: normal vs. EIS Flex (same heat, different hours)
       ROUND(SUM(d.hp_heat_normal_mwh * d.price_eur_mwh) / NULLIF(SUM(d.hp_heat_normal_mwh), 0), 2) AS avg_price_paid_normal_eur_mwh,
       ROUND(SUM(d.hp_heat_flex_mwh * d.price_eur_mwh) / NULLIF(SUM(d.hp_heat_flex_mwh), 0), 2) AS avg_price_paid_flex_eur_mwh,
       ROUND(AVG(d.price_eur_mwh), 2) AS avg_day_price_eur_mwh,
       COUNT_IF(d.hp_heat_flex_mwh > 0.001) AS flex_hp_running_hours,
       ROUND(SUM(d.hp_cost_normal_eur), 2) AS hp_cost_normal_eur,
       ROUND(SUM(d.hp_cost_flex_eur), 2) AS hp_cost_flex_eur,
       ROUND(SUM(d.flex_margin_eur), 2) AS flex_margin_eur,
       ROUND(SUM(IFF(d.flex_enabled, d.flex_margin_eur, 0)), 2) AS realised_flex_margin_eur,
       ROUND(SUM(IFF(d.flex_enabled, 0, d.flex_margin_eur)), 2) AS missed_flex_margin_eur,
       -- Margin split: contract share for Flex sites, 70 % assumed for baseline sites
       COALESCE(c.flex_share_eis_pct, 70) AS eis_share_pct,
       ROUND(SUM(d.flex_margin_eur) * COALESCE(c.flex_share_eis_pct, 70) / 100, 2) AS eis_margin_eur,
       ROUND(SUM(d.flex_margin_eur) * (100 - COALESCE(c.flex_share_eis_pct, 70)) / 100, 2) AS customer_margin_eur,
       ROUND(SUM(GREATEST(d.flex_storage_flow_mwh, 0)), 2) AS heat_shifted_via_storage_mwh
FROM {{ ref('eis_site_dispatch_hourly') }} d
JOIN {{ ref('eis_sites') }} s ON s.site_id = d.site_id
LEFT JOIN {{ ref('eis_contracts') }} c ON c.site_id = d.site_id
GROUP BY d.day, d.site_id, s.site_name, s.site_type, s.city, d.flex_enabled, c.flex_share_eis_pct
