-- EIS_ASSETS: asset register (CHP, heat pumps, boilers, thermal storage)
-- Hero sites have a fixed configuration; generated sites get a configuration derived from site type, size and Flex status
WITH hero_assets AS (
    SELECT * FROM VALUES
      ('S001','CHP-1','CHP','EC400',2019), ('S001','CHP-2','CHP','EC400',2019),
      ('S001','BOILER-1','BOILER','B2500',2019), ('S001','BOILER-2','BOILER','B2500',2019), ('S001','TES-1','THERMAL_STORAGE','TES',2019),
      ('S002','CHP-1','CHP','EC2000',2021), ('S002','HP-1','HEAT_PUMP','HP2000',2021), ('S002','HP-2','HEAT_PUMP','HP2000',2021),
      ('S002','BOILER-1','BOILER','B5000',2021), ('S002','TES-1','THERMAL_STORAGE','TES',2021),
      ('S003','CHP-1','CHP','EC2000',2020), ('S003','CHP-2','CHP','EC2000',2020),
      ('S003','HP-1','HEAT_PUMP','HP2000',2020), ('S003','HP-2','HEAT_PUMP','HP2000',2020), ('S003','HP-3','HEAT_PUMP','HP2000',2020),
      ('S003','HP-4','HEAT_PUMP','HP2000',2023), ('S003','HP-5','HEAT_PUMP','HP2000',2023),
      ('S003','BOILER-1','BOILER','B6000',2020), ('S003','BOILER-2','BOILER','B6000',2020), ('S003','TES-1','THERMAL_STORAGE','TES',2020),
      ('S004','CHP-1','CHP','EC400',2016), ('S004','HP-1','HEAT_PUMP','HP2000',2022), ('S004','HP-2','HEAT_PUMP','HP2000',2022),
      ('S004','BOILER-1','BOILER','B3000',2016), ('S004','BOILER-2','BOILER','B3000',2016), ('S004','TES-1','THERMAL_STORAGE','TES',2016),
      ('S005','CHP-1','CHP','EC400',2018), ('S005','CHP-2','CHP','EC400',2018),
      ('S005','BOILER-1','BOILER','B2500',2018), ('S005','TES-1','THERMAL_STORAGE','TES',2018)
    AS h(site_id, asset_code, asset_type, model, commissioning_year)
),
slots AS (
    SELECT * FROM VALUES ('CHP',1),('CHP',2),('HEAT_PUMP',1),('HEAT_PUMP',2),('BOILER',1),('BOILER',2),('THERMAL_STORAGE',1)
    AS s(asset_type, slot_no)
),
generated_assets AS (
    SELECT st.site_id,
           CASE sl.asset_type WHEN 'CHP' THEN 'CHP' WHEN 'HEAT_PUMP' THEN 'HP' WHEN 'BOILER' THEN 'BOILER' ELSE 'TES' END
               || '-' || sl.slot_no AS asset_code,
           sl.asset_type,
           CASE sl.asset_type
               WHEN 'CHP' THEN IFF(st.site_type IN ('DISTRICT_HEATING','INDUSTRIAL_PARK'), 'EC2000', 'EC400')
               -- Heat pumps are sized so that 2 units together match the peak demand (lets them produce a day's heat in ~12-14 h)
               WHEN 'HEAT_PUMP' THEN 'HP' || ROUND(st.heat_demand_peak_mw * 500)::VARCHAR
               WHEN 'BOILER' THEN 'B' || ROUND(st.heat_demand_peak_mw * 800)::VARCHAR
               ELSE 'TES' END AS model,
           2012 + MOD(ABS(HASH(st.site_id, 'year')), 12) AS commissioning_year,
           CASE sl.asset_type
               WHEN 'CHP' THEN 1 + MOD(ABS(HASH(st.site_id, 'n_chp')), 2)
               -- All Flex sites and ~2/3 of the baseline sites have heat pumps (the others are onboarding-ineligible)
               WHEN 'HEAT_PUMP' THEN IFF(st.flex_enabled OR MOD(ABS(HASH(st.site_id, 'n_hp')), 3) < 2, 2, 0)
               WHEN 'BOILER' THEN IFF(st.heat_demand_peak_mw > 5, 2, 1)
               ELSE 1 END AS units_at_site
    FROM {{ ref('eis_sites') }} st
    CROSS JOIN slots sl
    WHERE st.site_id > 'S005'
),
all_assets AS (
    SELECT site_id, asset_code, asset_type, model, commissioning_year FROM hero_assets
    UNION ALL
    SELECT site_id, asset_code, asset_type, model, commissioning_year FROM generated_assets
    WHERE SPLIT_PART(asset_code, '-', 2)::INT <= units_at_site
)
SELECT a.site_id || '-' || a.asset_code AS asset_id,
       a.site_id,
       a.asset_code,
       a.asset_type,
       CASE a.asset_type WHEN 'CHP' THEN 'EcoPower Energietechnik' WHEN 'HEAT_PUMP' THEN 'ThermaFlux Industrial Heat'
                         WHEN 'BOILER' THEN 'Kesselbau Nord' ELSE 'Speichertechnik Mitte' END AS oem,
       CASE a.asset_type WHEN 'CHP' THEN 'EcoPower ' WHEN 'HEAT_PUMP' THEN 'ThermaFlux ' WHEN 'BOILER' THEN 'Kessel ' ELSE 'Waermespeicher ' END
           || a.model AS model,
       CASE a.model WHEN 'EC400' THEN 0.40 WHEN 'EC2000' THEN 2.00 ELSE 0 END AS el_capacity_mw,
       CASE WHEN a.model = 'EC400' THEN 0.52
            WHEN a.model = 'EC2000' THEN 2.60
            WHEN a.asset_type = 'HEAT_PUMP' THEN TRY_TO_NUMBER(SUBSTR(a.model, 3)) / 1000.0
            WHEN a.asset_type = 'BOILER' THEN TRY_TO_NUMBER(SUBSTR(a.model, 2)) / 1000.0
            ELSE 0 END AS th_capacity_mw,
       IFF(a.asset_type = 'THERMAL_STORAGE', s.storage_capacity_mwh, 0) AS storage_capacity_mwh,
       CASE a.asset_type WHEN 'CHP' THEN 88 WHEN 'HEAT_PUMP' THEN 320 WHEN 'BOILER' THEN 92 END AS nominal_efficiency_pct,
       a.commissioning_year
FROM all_assets a
JOIN {{ ref('eis_sites') }} s ON s.site_id = a.site_id
