{{ config(materialized='semantic_view') }}

  TABLES (
    sites AS {{ ref('eis_sites') }}
      PRIMARY KEY (site_id)
      WITH SYNONYMS ('Standort', 'customer site', 'energy centre')
      COMMENT = 'EIS customer sites: hospitals, industrial parks, housing estates, district heating networks, campuses',
    assets AS {{ ref('eis_assets') }}
      PRIMARY KEY (asset_id)
      WITH SYNONYMS ('Anlage', 'unit', 'plant')
      COMMENT = 'Asset register: CHP units, heat pumps, boilers, thermal storage',
    asset_health AS {{ ref('v_eis_asset_health') }}
      PRIMARY KEY (asset_id)
      COMMENT = 'Asset health over the last 30 days: availability, efficiency trend, faults, open work order, health score',
    guarantees AS {{ ref('v_eis_guarantee_status') }}
      PRIMARY KEY (contract_id)
      WITH SYNONYMS ('contract', 'Vertrag', 'guarantee status', 'contract risk')
      COMMENT = 'Contract guarantees vs. actual performance over the rolling last 30 days and EUR penalty exposure',
    flex_margin AS {{ ref('v_eis_flex_margin') }}
      PRIMARY KEY (site_id, day)
      WITH SYNONYMS ('EIS Flex margin', 'flex saving')
      COMMENT = 'Daily EIS Flex margin per site: heat pump electricity cost normal vs. EIS Flex',
    heat_pump_schedule AS {{ ref('v_eis_dispatch_plan') }}
      PRIMARY KEY (site_id, plan_hour)
      WITH SYNONYMS ('Fahrplan', 'dispatch plan', 'schedule')
      COMMENT = 'Hourly EIS Flex heat pump schedule for the plan day (next day when prices are published)'
  )
  RELATIONSHIPS (
    assets_to_sites AS assets (site_id) REFERENCES sites,
    health_to_assets AS asset_health (asset_id) REFERENCES assets,
    guarantees_to_sites AS guarantees (site_id) REFERENCES sites,
    flex_to_sites AS flex_margin (site_id) REFERENCES sites,
    schedule_to_sites AS heat_pump_schedule (site_id) REFERENCES sites
  )
  FACTS (
    asset_health.availability_30d AS availability_30d_pct
      WITH SYNONYMS ('Verfuegbarkeit', 'availability') COMMENT = 'Technical availability over the last 30 days in percent',
    asset_health.efficiency_30d AS avg_efficiency_30d COMMENT = 'Average efficiency over the last 30 days (heat pumps: COP x 100)',
    asset_health.efficiency_trend AS efficiency_trend_pp_per_day COMMENT = 'Efficiency trend in percentage points per day (negative = degrading)',
    asset_health.fault_events AS fault_events_30d COMMENT = 'Number of fault trips in the last 30 days',
    asset_health.days_until_below_85 AS days_until_below_85_pct COMMENT = 'Projected days until a degrading CHP falls below 85 percent efficiency',
    asset_health.health_score AS health_score COMMENT = 'Health score 0-100 (lower is worse)',
    guarantees.guaranteed_availability AS guaranteed_availability_pct COMMENT = 'Contractually guaranteed availability in percent',
    guarantees.actual_availability AS actual_availability_pct COMMENT = 'Actual availability (rolling 30 days) according to the contract basis',
    guarantees.guaranteed_efficiency AS guaranteed_efficiency_pct COMMENT = 'Contractually guaranteed efficiency',
    guarantees.actual_efficiency AS actual_efficiency_pct COMMENT = 'Actual efficiency (rolling 30 days)',
    guarantees.penalty_exposure AS total_penalty_exposure_eur
      WITH SYNONYMS ('Poenale', 'penalty', 'Vertragsstrafe') COMMENT = 'Projected quarterly penalty in EUR if the current performance continues',
    flex_margin.price_paid_normal AS avg_price_paid_normal_eur_mwh COMMENT = 'Average power price the heat pump paid in normal operation in EUR/MWh',
    flex_margin.price_paid_flex AS avg_price_paid_flex_eur_mwh COMMENT = 'Average power price the heat pump paid with EIS Flex in EUR/MWh',
    flex_margin.margin AS flex_margin_eur COMMENT = 'Saved heat pump electricity cost in EUR (realised on Flex sites, missed on baseline sites)',
    flex_margin.eis_margin AS eis_margin_eur COMMENT = 'EIS share of the flex margin in EUR',
    heat_pump_schedule.price AS price_eur_mwh COMMENT = 'Day-ahead price of the plan hour in EUR/MWh',
    heat_pump_schedule.planned_heat AS planned_hp_heat_mwh COMMENT = 'Planned heat pump heat output in MWh',
    heat_pump_schedule.storage_soc AS expected_storage_soc_pct COMMENT = 'Expected storage state of charge in percent',
    heat_pump_schedule.expected_saving AS expected_margin_eur COMMENT = 'Expected saving vs. normal operation in EUR'
  )
  DIMENSIONS (
    sites.site_id AS site_id COMMENT = 'Site ID, e.g. S001',
    sites.site_name AS site_name WITH SYNONYMS ('Standortname', 'site') COMMENT = 'Site name, e.g. Klinikum Hamburg-Nord, Waermenetz Hamburg-Altona',
    sites.site_type AS site_type COMMENT = 'HOSPITAL, INDUSTRIAL_PARK, HOUSING, DISTRICT_HEATING, CAMPUS',
    sites.city AS city WITH SYNONYMS ('Stadt') COMMENT = 'City',
    sites.flex_enabled AS flex_enabled WITH SYNONYMS ('EIS Flex enrolled') COMMENT = 'TRUE if the site is enrolled in EIS Flex',
    assets.asset_id AS asset_id COMMENT = 'Asset ID = site ID + unit code, e.g. S001-CHP-2',
    assets.asset_code AS asset_code COMMENT = 'Unit code within the site, e.g. CHP-2, HP-1',
    assets.asset_type AS asset_type
      WITH SYNONYMS ('BHKW', 'Waermepumpe', 'Kessel', 'Waermespeicher')
      COMMENT = 'CHP (BHKW), HEAT_PUMP (Waermepumpe), BOILER (Kessel), THERMAL_STORAGE (Waermespeicher)',
    assets.model AS model COMMENT = 'Model, e.g. EcoPower EC400',
    asset_health.health_status AS health_status COMMENT = 'GOOD, WARNING or CRITICAL',
    asset_health.top_fault_code AS top_fault_code COMMENT = 'Most frequent fault code in the last 30 days, e.g. F-217',
    asset_health.open_work_order_note AS open_work_order_note COMMENT = 'Technician note of the open work order, if any',
    guarantees.contract_id AS contract_id COMMENT = 'Contract number, e.g. EIS-C-0001',
    guarantees.guarantee_status AS guarantee_status COMMENT = 'OK, WATCH (less than 1 point headroom) or AT_RISK (below guarantee)',
    guarantees.availability_basis AS availability_basis COMMENT = 'PER_UNIT, AVERAGE or SUPPLY',
    guarantees.worst_unit AS worst_unit COMMENT = 'Unit with the lowest availability under the contract',
    flex_margin.margin_day AS day COMMENT = 'Day of the flex margin',
    flex_margin.program_status AS program_status COMMENT = 'EIS_FLEX (enrolled) or BASELINE (not enrolled)',
    heat_pump_schedule.plan_date AS plan_date COMMENT = 'Date the schedule is for',
    heat_pump_schedule.is_next_day AS is_next_day COMMENT = 'TRUE if the schedule is for tomorrow, FALSE if tomorrow''s prices are not published yet',
    heat_pump_schedule.hour_of_day AS hour_of_day COMMENT = 'Hour of day 0-23 (CET)',
    heat_pump_schedule.heat_pump_on AS heat_pump_on COMMENT = 'TRUE if the heat pump is scheduled to run in this hour',
    heat_pump_schedule.storage_action AS storage_action COMMENT = 'CHARGE, DISCHARGE or HOLD'
  )
  METRICS (
    guarantees.total_penalty_exposure AS SUM(guarantees.penalty_exposure)
      WITH SYNONYMS ('total penalty', 'Poenale gesamt') COMMENT = 'Total projected penalty exposure in EUR',
    flex_margin.total_flex_margin AS SUM(flex_margin.margin) COMMENT = 'Total saved heat pump electricity cost in EUR',
    flex_margin.total_eis_margin AS SUM(flex_margin.eis_margin) COMMENT = 'Total EIS share of the flex margin in EUR',
    heat_pump_schedule.total_expected_saving AS SUM(heat_pump_schedule.expected_saving) COMMENT = 'Total expected saving of the schedule in EUR'
  )
  COMMENT = 'EIS Operations: sites, assets, asset health, contract guarantees, EIS Flex margin and heat pump schedule'
  AI_SQL_GENERATION 'EIS = EPOWER Infrastructure Solutions, operator of CHP units (BHKW), large heat pumps, boilers and thermal storage at customer sites in Germany. Heat pump efficiency values are COP x 100 (320 = COP 3.2). Guarantee status and asset health use the rolling last 30 days as the leading indicator for the quarterly contract guarantee. EIS Flex only shifts heat pump operation into the cheapest hours of each day using thermal storage; the flex margin is the saved heat pump electricity cost for the same heat. Realised margin = program_status EIS_FLEX; missed margin = program_status BASELINE (sites not enrolled). For the heat pump schedule always return plan_date and is_next_day. Use ILIKE for site names, e.g. site_name ILIKE ''%Altona%''. Amounts in EUR, energy in MWh, local time CET.'
