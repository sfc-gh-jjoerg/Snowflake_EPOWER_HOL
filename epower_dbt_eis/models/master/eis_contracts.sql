-- EIS_CONTRACTS: one long-term contract per site with performance guarantees
-- Hero contracts (S001-S003) mirror the contract documents in docs/; the setup notebook's AI_EXTRACT step reads
-- the guarantee clauses from the documents and checks them against this table.
--   availability_basis: PER_UNIT = every unit must meet the guarantee | AVERAGE = average over units | SUPPLY = heat supply level
--   availability_scope: which asset types count (CHP | CHP_HP)
WITH hero AS (
    SELECT * FROM VALUES
      ('EIS-C-0001','S001','CONTRACTING','2019-01-01','2034-12-31',1850000,97.0,'PER_UNIT','CHP',85.0,'CHP',45000,30000,NULL),
      ('EIS-C-0002','S002','EAAS','2021-04-01','2036-03-31',2400000,96.0,'AVERAGE','CHP_HP',300.0,'HEAT_PUMP',25000,2000,60),
      ('EIS-C-0003','S003','HEAT_SUPPLY','2020-10-01','2040-09-30',3200000,99.5,'SUPPLY','CHP_HP',85.0,'CHP',60000,25000,70),
      ('EIS-C-0004','S004','HEAT_SUPPLY','2016-01-01','2031-12-31',950000,97.0,'AVERAGE','CHP_HP',85.0,'CHP',20000,15000,NULL),
      ('EIS-C-0005','S005','CONTRACTING','2018-07-01','2033-06-30',1100000,97.0,'PER_UNIT','CHP',85.0,'CHP',20000,15000,NULL)
    AS h(contract_id, site_id, contract_type, start_date, end_date, annual_fee_eur,
         guaranteed_availability_pct, availability_basis, availability_scope,
         guaranteed_efficiency_pct, efficiency_scope, penalty_availability_eur_per_pt, penalty_efficiency_eur_per_pt, flex_share_eis_pct)
)
SELECT contract_id, site_id, contract_type, start_date::DATE AS start_date, end_date::DATE AS end_date, annual_fee_eur,
       guaranteed_availability_pct, availability_basis, availability_scope,
       guaranteed_efficiency_pct, efficiency_scope, penalty_availability_eur_per_pt, penalty_efficiency_eur_per_pt,
       flex_share_eis_pct, 'GENERATED' AS terms_source
FROM hero
UNION ALL
SELECT 'EIS-C-' || LPAD(SUBSTR(s.site_id, 2), 4, '0') AS contract_id,
       s.site_id,
       CASE MOD(ABS(HASH(s.site_id, 'ctype')), 3) WHEN 0 THEN 'CONTRACTING' WHEN 1 THEN 'EAAS' ELSE 'HEAT_SUPPLY' END,
       DATEADD(MONTH, -MOD(ABS(HASH(s.site_id, 'start')), 120), DATE_TRUNC('MONTH', CURRENT_DATE())) AS start_date,
       DATEADD(YEAR, 15, DATEADD(MONTH, -MOD(ABS(HASH(s.site_id, 'start')), 120), DATE_TRUNC('MONTH', CURRENT_DATE()))) AS end_date,
       ROUND(s.heat_demand_peak_mw * (220000 + MOD(ABS(HASH(s.site_id, 'fee')), 1000) * 100), -3) AS annual_fee_eur,
       96.0 + MOD(ABS(HASH(s.site_id, 'avail')), 3) * 0.5 AS guaranteed_availability_pct,
       'AVERAGE', 'CHP_HP',
       85.0, 'CHP',
       ROUND(s.heat_demand_peak_mw * 6000, -3) AS penalty_availability_eur_per_pt,
       ROUND(s.heat_demand_peak_mw * 4000, -3) AS penalty_efficiency_eur_per_pt,
       IFF(s.flex_enabled, IFF(MOD(ABS(HASH(s.site_id, 'share')), 2) = 0, 60, 70), NULL) AS flex_share_eis_pct,
       'GENERATED'
FROM {{ ref('eis_sites') }} s
WHERE s.site_id > 'S005'
