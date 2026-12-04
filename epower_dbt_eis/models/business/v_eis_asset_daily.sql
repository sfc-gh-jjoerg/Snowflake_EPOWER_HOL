-- Daily asset KPIs (compact grain for the semantic view)
SELECT day, asset_id, site_id, asset_type,
       COUNT_IF(status IN ('RUNNING', 'ACTIVE')) AS running_hours,
       COUNT_IF(status = 'FAULT') AS fault_hours,
       ROUND(SUM(heat_output_mwh), 2) AS heat_output_mwh,
       ROUND(SUM(el_output_mwh), 2) AS el_output_mwh,
       ROUND(SUM(el_consumption_mwh), 2) AS el_consumption_mwh,
       ROUND(SUM(gas_consumption_mwh), 2) AS gas_consumption_mwh,
       ROUND(AVG(efficiency_pct), 2) AS avg_efficiency_pct,
       ROUND(AVG(storage_soc_pct), 1) AS avg_storage_soc_pct,
       COUNT_IF(alarm_level = 'WARNING') AS warning_count,
       COUNT_IF(alarm_level = 'TRIP') AS trip_hours
FROM {{ ref('eis_asset_telemetry') }}
GROUP BY day, asset_id, site_id, asset_type
