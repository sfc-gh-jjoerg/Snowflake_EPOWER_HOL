-- ========================================================================
-- EPOWER Energy Demo - Full Cleanup Script
-- Run with ACCOUNTADMIN role to ensure all objects can be dropped.
--
-- This script handles cleanup for ALL modules (1-7).
-- It is safe to run even if only some modules were deployed.
--
-- DEPENDENCY ORDER:
--   1. Remove agents from Snowflake Intelligence (incl. Module 7 EIS agent)
--   2. Drop VPP Monitor app service (Module 2)
--   3. Detach network policy from Postgres instance (Module 3)
--   4. Drop Postgres instance (Module 3)
--   5. Drop network policy and rule (Module 3)
--   6. Drop integrations
--   7. Drop database (includes all schemas, tables, views, tasks, dbt projects, agents)
--   8. Drop warehouse
--   9. Drop role
--
-- Not touched: your Snowsight workspaces (e.g. EPOWER) and published CoWork artifacts.
-- ========================================================================

USE ROLE ACCOUNTADMIN;
-- No USE WAREHOUSE: every statement below is DDL, and EPOWER_COMPUTE may already be gone on a re-run

-- ========================================================================
-- STEP 1: REMOVE AGENTS FROM SNOWFLAKE INTELLIGENCE
-- ========================================================================
BEGIN
    ALTER SNOWFLAKE INTELLIGENCE snowflake_intelligence_object_default 
        DROP AGENT EPOWER_DEMO.EPOWER_GOLD.EPOWER_AGENT;
EXCEPTION
    WHEN OTHER THEN NULL;
END;
BEGIN
    ALTER SNOWFLAKE INTELLIGENCE snowflake_intelligence_object_default 
        DROP AGENT EPOWER_DEMO.EPOWER_GOLD.EPOWER_OPS_AGENT;
EXCEPTION
    WHEN OTHER THEN NULL;
END;
BEGIN
    ALTER SNOWFLAKE INTELLIGENCE snowflake_intelligence_object_default 
        DROP AGENT EPOWER_DEMO.EPOWER_GOLD.EPOWER_COMMERCIAL_AGENT;
EXCEPTION
    WHEN OTHER THEN NULL;
END;
BEGIN
    ALTER SNOWFLAKE INTELLIGENCE snowflake_intelligence_object_default 
        DROP AGENT EPOWER_DEMO.EPOWER_GOLD.EPOWER_PEOPLE_AGENT;
EXCEPTION
    WHEN OTHER THEN NULL;
END;
-- Module 7: EIS Operations Agent (all other Module 7 objects live in schema
-- EPOWER_DEMO.EIS_GOLD and are removed with the database in step 7)
BEGIN
    ALTER SNOWFLAKE INTELLIGENCE snowflake_intelligence_object_default 
        DROP AGENT EPOWER_DEMO.EIS_GOLD.EIS_OPERATIONS_AGENT;
EXCEPTION
    WHEN OTHER THEN NULL;
END;

-- ========================================================================
-- STEP 2: DROP VPP MONITOR APP SERVICE (Module 2)
-- Must happen before dropping EPOWER_DEMO database since the app queries
-- views in that database. Also removes the artifact repo and code stage.
-- Safe to skip if Module 2 was never deployed (IF EXISTS).
-- Note: SNOWFLAKE_APPS database may not exist if App Development Setup
-- was never run — wrap in BEGIN/EXCEPTION to handle gracefully.
-- ========================================================================
BEGIN
    DROP APPLICATION SERVICE IF EXISTS SNOWFLAKE_APPS.PUBLIC.EPOWER_VPP_MONITOR;
    DROP ARTIFACT REPOSITORY IF EXISTS SNOWFLAKE_APPS.PUBLIC.EPOWER_VPP_MONITOR_REPO;
    DROP STAGE IF EXISTS SNOWFLAKE_APPS.PUBLIC.EPOWER_VPP_MONITOR_CODE;
EXCEPTION
    WHEN OTHER THEN NULL;  -- SNOWFLAKE_APPS database may not exist
END;

-- ========================================================================
-- STEP 3: DETACH NETWORK POLICY FROM POSTGRES INSTANCE (Module 3)
-- Must happen BEFORE dropping the network policy. A policy cannot be
-- dropped while still assigned to an entity.
-- ========================================================================
BEGIN
    ALTER POSTGRES INSTANCE MY_EPOWER_PORTAL UNSET NETWORK_POLICY;
EXCEPTION
    WHEN OTHER THEN NULL;  -- Instance may not exist if Module 3 was not run
END;

-- ========================================================================
-- STEP 4: DROP POSTGRES INSTANCE (Module 3)
-- ========================================================================
DROP POSTGRES INSTANCE IF EXISTS MY_EPOWER_PORTAL;

-- ========================================================================
-- STEP 5: DROP NETWORK POLICY AND RULE (Module 3)
-- Now safe — policy is no longer attached to any entity.
-- The rule was created in the EPOWER_DEMO context; the block keeps the
-- script running if the database is already gone (the rule went with it).
-- ========================================================================
DROP NETWORK POLICY IF EXISTS EPOWER_PG_POLICY;
BEGIN
    USE DATABASE EPOWER_DEMO;
    DROP NETWORK RULE IF EXISTS EPOWER_PG_INGRESS;
EXCEPTION
    WHEN OTHER THEN NULL;  -- EPOWER_DEMO does not exist
END;

-- ========================================================================
-- STEP 6: DROP INTEGRATIONS
-- ========================================================================
DROP CATALOG INTEGRATION IF EXISTS PORTAL_POSTGRES_CATALOG;
DROP EXTERNAL ACCESS INTEGRATION IF EXISTS EPOWER_EXTERNAL_ACCESS;
DROP API INTEGRATION IF EXISTS git_api_integration_energy;

-- ========================================================================
-- STEP 7: DROP DATABASE (includes all schemas, tables, views, stages, etc.)
-- ========================================================================
DROP DATABASE IF EXISTS EPOWER_DEMO;

-- ========================================================================
-- STEP 8: DROP WAREHOUSE
-- ========================================================================
DROP WAREHOUSE IF EXISTS EPOWER_COMPUTE;

-- ========================================================================
-- STEP 9: DROP ROLE
-- ========================================================================
SET current_user_name = CURRENT_USER();
ALTER USER IDENTIFIER($current_user_name) SET DEFAULT_ROLE = 'SYSADMIN';
DROP ROLE IF EXISTS EPOWER_ROLE;

-- ========================================================================
-- DONE
-- ========================================================================
SELECT 'EPOWER Demo cleanup completed!' AS status;
