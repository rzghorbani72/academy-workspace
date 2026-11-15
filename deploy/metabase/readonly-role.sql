-- Run once as the DB owner. Metabase connects as this role: it can read every
-- table and can never write, so a dashboard query cannot touch money or learning data.
CREATE ROLE metabase_ro WITH LOGIN PASSWORD 'CHANGE_ME';
GRANT CONNECT ON DATABASE postgres TO metabase_ro;
GRANT USAGE ON SCHEMA public TO metabase_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO metabase_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO metabase_ro;
-- Keep raw secrets and PII-heavy tables out of BI.
REVOKE SELECT ON "RefreshToken", "Session", "Otp", "LegalAcceptance" FROM metabase_ro;
