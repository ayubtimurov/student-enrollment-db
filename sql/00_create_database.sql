-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 00 - Create the database (run while connected to the "postgres" DB)
--  Target DBMS: PostgreSQL 16+ (developed and tested on PostgreSQL 18)
-- =============================================================================

DROP DATABASE IF EXISTS university_records WITH (FORCE);

CREATE DATABASE university_records
    WITH ENCODING   = 'UTF8'
         TEMPLATE   = template0
         LC_COLLATE = 'C'
         LC_CTYPE   = 'C';

COMMENT ON DATABASE university_records IS
    'Student Enrollment and Academic Records System (Modeling and Database Systems course project)';
