-- Demo moment 3: the heat pump schedule must have a plan day for the hero
-- district heating network (Waermenetz Hamburg-Altona, S003).
-- Returns a row (= test failure) when the plan is empty.
SELECT 'V_EIS_DISPATCH_PLAN has no rows for S003' AS failure
WHERE NOT EXISTS (SELECT 1 FROM {{ ref('v_eis_dispatch_plan') }} WHERE site_id = 'S003')
