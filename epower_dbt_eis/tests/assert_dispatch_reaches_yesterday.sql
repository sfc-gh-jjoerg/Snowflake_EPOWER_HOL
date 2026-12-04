-- Story freshness: the rolling window must reach yesterday, otherwise the
-- 30-day guarantee, health and EIS Flex views are (partly) empty.
-- Returns a row (= test failure) when the latest dispatch day is older than yesterday.
SELECT MAX(day) AS latest_day
FROM {{ ref('eis_site_dispatch_hourly') }}
HAVING MAX(day) < DATEADD(DAY, -1, CURRENT_DATE())
