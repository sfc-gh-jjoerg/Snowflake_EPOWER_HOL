-- EIS_SITES: 5 hero sites + 115 generated sites across Germany
WITH hero AS (
    SELECT * FROM VALUES
      ('S001','Klinikum Hamburg-Nord','HOSPITAL','Klinikum Hamburg-Nord gGmbH','Hamburg','Hamburg',53.6290,10.0130,FALSE,3.0,20.0),
      ('S002','Chemiepark Leuna Prozesswaerme','INDUSTRIAL_PARK','Chemiepark Leuna Infrastruktur GmbH','Leuna','Sachsen-Anhalt',51.3170,12.0170,TRUE,6.0,60.0),
      ('S003','Waermenetz Hamburg-Altona','DISTRICT_HEATING','Stadtwerke-Quartiersgesellschaft Hamburg-Altona mbH','Hamburg','Hamburg',53.5500,9.9350,TRUE,10.0,400.0),
      ('S004','Wohnquartier Muenchen-Riem','HOUSING','Wohnbau Riem eG','Muenchen','Bayern',48.1330,11.6900,FALSE,5.0,30.0),
      ('S005','Campus Universitaet Kiel','CAMPUS','Christian-Albrechts-Universitaet zu Kiel','Kiel','Schleswig-Holstein',54.3470,10.1130,FALSE,3.0,12.0)
    AS t(site_id, site_name, site_type, customer_name, city, state, lat, lon, flex_enabled, heat_demand_peak_mw, storage_capacity_mwh)
),
cities AS (
    SELECT * FROM VALUES
      (0,'Berlin','Berlin',52.52,13.40),(1,'Hamburg','Hamburg',53.55,10.00),(2,'Muenchen','Bayern',48.14,11.58),
      (3,'Koeln','Nordrhein-Westfalen',50.94,6.96),(4,'Frankfurt am Main','Hessen',50.11,8.68),(5,'Stuttgart','Baden-Wuerttemberg',48.78,9.18),
      (6,'Duesseldorf','Nordrhein-Westfalen',51.23,6.78),(7,'Leipzig','Sachsen',51.34,12.37),(8,'Dortmund','Nordrhein-Westfalen',51.51,7.47),
      (9,'Essen','Nordrhein-Westfalen',51.46,7.01),(10,'Bremen','Bremen',53.08,8.80),(11,'Dresden','Sachsen',51.05,13.74),
      (12,'Hannover','Niedersachsen',52.37,9.73),(13,'Nuernberg','Bayern',49.45,11.08),(14,'Regensburg','Bayern',49.01,12.10),
      (15,'Magdeburg','Sachsen-Anhalt',52.12,11.63),(16,'Rostock','Mecklenburg-Vorpommern',54.09,12.10),(17,'Kassel','Hessen',51.31,9.48),
      (18,'Mannheim','Baden-Wuerttemberg',49.49,8.47),(19,'Erfurt','Thueringen',50.98,11.03)
    AS c(city_idx, city, state, lat, lon)
),
types AS (
    SELECT * FROM VALUES
      (0,'HOSPITAL','Klinikum',3.0),(1,'INDUSTRIAL_PARK','Industriepark',5.0),(2,'HOUSING','Wohnquartier',2.5),
      (3,'DISTRICT_HEATING','Waermenetz',8.0),(4,'CAMPUS','Campus',2.5),(5,'HOUSING','Quartier',2.5),(6,'INDUSTRIAL_PARK','Werk',5.0)
    AS ty(type_idx, site_type, prefix, base_peak_mw)
),
generated AS (
    SELECT 'S' || LPAD((SEQ4() + 6)::VARCHAR, 3, '0') AS site_id
    FROM TABLE(GENERATOR(ROWCOUNT => 115))
),
generated_sites AS (
    SELECT g.site_id,
           ty.prefix || ' ' || c.city || ' ' || g.site_id AS site_name,
           ty.site_type,
           ty.prefix || ' ' || c.city || ' Betriebs GmbH' AS customer_name,
           c.city, c.state,
           ROUND(c.lat + (MOD(ABS(HASH(g.site_id, 'lat')), 1000) / 1000.0 - 0.5) * 0.12, 4) AS lat,
           ROUND(c.lon + (MOD(ABS(HASH(g.site_id, 'lon')), 1000) / 1000.0 - 0.5) * 0.18, 4) AS lon,
           MOD(ABS(HASH(g.site_id, 'flex')), 100) < 60 AS flex_enabled,
           ROUND(ty.base_peak_mw * (0.6 + MOD(ABS(HASH(g.site_id, 'demand')), 1000) / 1000.0 * 0.8), 1) AS heat_demand_peak_mw
    FROM generated g
    JOIN cities c ON c.city_idx = MOD(ABS(HASH(g.site_id, 'city')), 20)
    JOIN types ty ON ty.type_idx = MOD(ABS(HASH(g.site_id, 'type')), 7)
)
SELECT site_id, site_name, site_type, customer_name, city, state, lat, lon, flex_enabled,
       heat_demand_peak_mw, storage_capacity_mwh
FROM hero
UNION ALL
SELECT site_id, site_name, site_type, customer_name, city, state, lat, lon, flex_enabled,
       heat_demand_peak_mw,
       ROUND(heat_demand_peak_mw * IFF(flex_enabled, 6, 3), 0) AS storage_capacity_mwh
FROM generated_sites
