-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 12 - Physical design check: query plans with and without indexes
--  Each experiment drops an index INSIDE a transaction, shows the plan, rolls
--  back (the index comes back) and shows the plan again.
--  Run: psql -d university_records -f sql/12_index_benchmark.sql
-- =============================================================================

SET search_path TO academic, public;
\pset footer off
SELECT section_id AS s FROM course_section ORDER BY section_id DESC LIMIT 1 OFFSET 200 \gset

\echo '\n=== E1. Seat count of one section (runs at every registration)'
\echo '--- without ix_enrollment_section_status'
BEGIN;
DROP INDEX ix_enrollment_section_status;
EXPLAIN (ANALYZE, BUFFERS OFF, TIMING OFF, SUMMARY ON)
SELECT count(*) FROM enrollment WHERE section_id = :s AND enrollment_status IN ('ENROLLED', 'COMPLETED');
ROLLBACK;
\echo '--- with ix_enrollment_section_status'
EXPLAIN (ANALYZE, BUFFERS OFF, TIMING OFF, SUMMARY ON)
SELECT count(*) FROM enrollment WHERE section_id = :s AND enrollment_status IN ('ENROLLED', 'COMPLETED');

\echo '\n=== E2. Case-insensitive name search'
\echo '--- without ix_person_name'
BEGIN;
DROP INDEX ix_person_name;
EXPLAIN (ANALYZE, BUFFERS OFF, TIMING OFF, SUMMARY ON)
SELECT person_id, first_name, last_name FROM person WHERE lower(last_name) = 'garcia';
ROLLBACK;
\echo '--- with ix_person_name (expression index)'
EXPLAIN (ANALYZE, BUFFERS OFF, TIMING OFF, SUMMARY ON)
SELECT person_id, first_name, last_name FROM person WHERE lower(last_name) = 'garcia';

\echo '\n=== E3. Transcript of one student (uses the UNIQUE (student_id, section_id) index)'
EXPLAIN (ANALYZE, BUFFERS OFF, TIMING OFF, SUMMARY ON)
SELECT * FROM v_transcript WHERE student_id = (SELECT person_id FROM user_account WHERE db_username = 'demo_student');

\echo '\n=== E4. Index inventory and size'
SELECT indexrelname AS index, relname AS "table", pg_size_pretty(pg_relation_size(indexrelid)) AS size, idx_scan AS scans
FROM pg_stat_user_indexes WHERE schemaname = 'academic'
ORDER BY relname, indexrelname;
