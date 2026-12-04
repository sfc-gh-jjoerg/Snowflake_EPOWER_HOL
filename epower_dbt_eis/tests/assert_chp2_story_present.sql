-- Demo moment 1: the planted root-cause story on Klinikum Hamburg-Nord CHP-2
-- must be visible in the rolling 30-day health view (faults + falling efficiency).
-- Returns a row (= test failure) when the story is missing.
SELECT 'S001-CHP-2 story missing in V_EIS_ASSET_HEALTH' AS failure
WHERE NOT EXISTS (
    SELECT 1 FROM {{ ref('v_eis_asset_health') }}
    WHERE asset_id = 'S001-CHP-2' AND fault_events_30d >= 3 AND efficiency_trend_pp_per_day < 0
)
