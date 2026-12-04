-- EIS_FAULT_EVENTS: unplanned outages (planted story events + random background faults)
WITH planted AS (
    SELECT * FROM VALUES
      ('S001-CHP-2', 'F-217', -24, 10, 12),
      ('S001-CHP-2', 'F-217', -15, 14, 14),
      ('S001-CHP-2', 'F-217',  -6,  2, 17),
      ('S002-HP-1',  'H-512', -16,  6, 72),
      ('S005-CHP-1', 'F-142', -11,  8, 26)
    AS p(asset_id, fault_code, day_offset, start_hour, duration_h)
),
random_faults AS (
    SELECT a.asset_id,
           CASE a.asset_type
               WHEN 'CHP' THEN ARRAY_CONSTRUCT('F-101','F-142','F-305','F-410')[MOD(ABS(HASH(a.asset_id, 'code')), 4)]::VARCHAR
               WHEN 'HEAT_PUMP' THEN ARRAY_CONSTRUCT('H-110','H-220','H-305')[MOD(ABS(HASH(a.asset_id, 'code')), 3)]::VARCHAR
               ELSE 'K-01' END AS fault_code,
           -(1 + MOD(ABS(HASH(a.asset_id, 'day')), 59)) AS day_offset,
           MOD(ABS(HASH(a.asset_id, 'hour')), 24) AS start_hour,
           2 + MOD(ABS(HASH(a.asset_id, 'dur')), 7) AS duration_h
    FROM {{ ref('eis_assets') }} a
    WHERE a.asset_type IN ('CHP', 'HEAT_PUMP', 'BOILER')
      AND a.site_id > 'S005'                                   -- hero sites only carry planted events
      AND MOD(ABS(HASH(a.asset_id, 'fault')), 100) < 20       -- ~20 % of assets had one short fault
),
events AS (
    SELECT asset_id, fault_code, day_offset, start_hour, duration_h, TRUE AS is_planted FROM planted
    UNION ALL
    SELECT asset_id, fault_code, day_offset, start_hour, duration_h, FALSE FROM random_faults
)
SELECT 'FE-' || LPAD(ROW_NUMBER() OVER (ORDER BY e.asset_id, e.day_offset)::VARCHAR, 4, '0') AS event_id,
       e.asset_id,
       a.site_id,
       e.fault_code,
       CASE e.fault_code
           WHEN 'F-101' THEN 'Generator overcurrent'
           WHEN 'F-142' THEN 'Low lube oil pressure'
           WHEN 'F-217' THEN 'Exhaust heat exchanger fouling - high exhaust temperature'
           WHEN 'F-305' THEN 'Cooling water over-temperature'
           WHEN 'F-410' THEN 'Ignition misfire'
           WHEN 'H-110' THEN 'High pressure trip'
           WHEN 'H-220' THEN 'Compressor motor overload'
           WHEN 'H-305' THEN 'Low source temperature'
           WHEN 'H-512' THEN 'Frequency converter fault'
           WHEN 'K-01'  THEN 'Burner flame failure'
       END AS fault_description,
       DATEADD(HOUR, e.start_hour, DATEADD(DAY, e.day_offset, CURRENT_DATE())::TIMESTAMP_NTZ) AS start_ts,
       DATEADD(HOUR, e.start_hour + e.duration_h, DATEADD(DAY, e.day_offset, CURRENT_DATE())::TIMESTAMP_NTZ) AS end_ts,
       e.duration_h,
       e.is_planted
FROM events e
JOIN {{ ref('eis_assets') }} a ON a.asset_id = e.asset_id
