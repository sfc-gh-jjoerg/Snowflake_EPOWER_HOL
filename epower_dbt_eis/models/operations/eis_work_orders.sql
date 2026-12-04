-- EIS_WORK_ORDERS: preventive maintenance + one corrective work order per fault event
WITH technicians AS (
    SELECT ARRAY_CONSTRUCT('M. Becker','S. Yilmaz','J. Hoffmann','A. Nowak','L. Schulz','K. Petersen','T. Wagner','N. Richter') AS names
),
preventive AS (
    SELECT a.asset_id, a.site_id, a.asset_type, s.n,
           DATEADD(HOUR, 8 + MOD(ABS(HASH(a.asset_id, s.n, 'h')), 6),
                   DATEADD(DAY, -(1 + MOD(ABS(HASH(a.asset_id, s.n, 'd')), 59)), CURRENT_DATE())::TIMESTAMP_NTZ) AS created_ts
    FROM {{ ref('eis_assets') }} a
    CROSS JOIN (SELECT 1 AS n UNION ALL SELECT 2) s
    WHERE a.asset_type IN ('CHP', 'HEAT_PUMP', 'BOILER')
),
corrective AS (
    SELECT f.*,
           ROW_NUMBER() OVER (PARTITION BY f.asset_id ORDER BY f.start_ts DESC) AS recency
    FROM {{ ref('eis_fault_events') }} f
),
orders AS (
    SELECT p.asset_id, p.site_id, p.created_ts,
           DATEADD(HOUR, 4, p.created_ts) AS closed_ts,
           'PREVENTIVE' AS wo_type, NULL AS fault_code,
           CASE p.asset_type
               WHEN 'CHP' THEN 'Scheduled service: oil and filter change, spark plug inspection'
               WHEN 'HEAT_PUMP' THEN 'Scheduled service: source filter cleaning, refrigerant leak check'
               ELSE 'Scheduled service: burner inspection and flue gas measurement' END AS description,
           'CLOSED' AS status, NULL AS spare_part_kit,
           400 + MOD(ABS(HASH(p.asset_id, p.n, 'cost')), 1200) AS cost_eur,
           MOD(ABS(HASH(p.asset_id, p.n, 'tech')), 8) AS tech_idx
    FROM preventive p
    UNION ALL
    SELECT c.asset_id, c.site_id, c.start_ts,
           CASE WHEN c.asset_id = 'S001-CHP-2' AND c.recency = 1 THEN NULL ELSE c.end_ts END,
           'CORRECTIVE', c.fault_code,
           CASE
               WHEN c.asset_id = 'S001-CHP-2' AND c.recency = 1
                   THEN 'F-217 trip again (3rd time in 3 weeks). High exhaust temperature after heat exchanger. Unit restarted, root cause not resolved. Cleaning to be scheduled - no spare part ordered yet.'
               WHEN c.asset_id = 'S001-CHP-2'
                   THEN 'F-217 trip - high exhaust temperature. Alarm reset and unit restarted. No further action.'
               WHEN c.fault_code = 'H-512'
                   THEN 'H-512 frequency converter failure. Replacement module TF-KIT-512 taken from central warehouse, installed and commissioned.'
               WHEN c.fault_code = 'F-142'
                   THEN 'F-142 low lube oil pressure. Oil pump replaced, oil level corrected, test run OK.'
               ELSE c.fault_description || ' - fault cleared, unit restarted.'
           END,
           CASE WHEN c.asset_id = 'S001-CHP-2' AND c.recency = 1 THEN 'OPEN' ELSE 'CLOSED' END,
           CASE WHEN c.fault_code = 'H-512' THEN 'TF-KIT-512' END,
           CASE WHEN c.fault_code = 'H-512' THEN 18500 WHEN c.fault_code = 'F-142' THEN 6200
                ELSE 300 + MOD(ABS(HASH(c.event_id, 'cost')), 900) END,
           MOD(ABS(HASH(c.event_id, 'tech')), 8)
    FROM corrective c
)
SELECT 'WO-' || LPAD(ROW_NUMBER() OVER (ORDER BY o.created_ts, o.asset_id)::VARCHAR, 5, '0') AS wo_id,
       o.asset_id, o.site_id, o.created_ts, o.closed_ts, o.wo_type, o.fault_code, o.description, o.status,
       o.spare_part_kit, o.cost_eur,
       t.names[o.tech_idx]::VARCHAR AS technician
FROM orders o
CROSS JOIN technicians t
