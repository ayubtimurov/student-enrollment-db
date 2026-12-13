#!/usr/bin/env bash
# =============================================================================
#  Concurrency demonstration: two students race for the LAST seat of a section.
#
#  Session A registers inside a transaction and keeps it open for 3 seconds.
#  Session B tries to register for the same section 1 second later. Because the
#  capacity trigger locks the section row (SELECT ... FOR UPDATE), session B
#  waits until A commits, then sees the section full and is waitlisted -
#  the section is never overbooked. All changes are undone at the end.
#  Uses the libpq environment (PGHOST, PGPORT, PGUSER, PGPASSWORD).
# =============================================================================
set -euo pipefail
DB=university_records
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"
P=(psql -X -q -t -A -v ON_ERROR_STOP=1 -d "$DB")

# pick an open next-term section and two students who may both register for it
read -r SEC A B <<<"$("${P[@]}" -F ' ' -c "
SET search_path TO academic;
WITH sec AS (
    SELECT s.section_id FROM course_section s JOIN course c USING (course_id)
    WHERE s.term_id = (SELECT term_id FROM academic_term WHERE term_status = 'REGISTRATION_OPEN')
      AND s.section_status = 'OPEN' AND c.course_level = 100 AND c.course_code <> 'ENGL100'
    ORDER BY s.section_id LIMIT 1),
cand AS (
    SELECT st.student_id FROM student st, sec
    CROSS JOIN LATERAL fn_registration_error(st.student_id, sec.section_id) r
    WHERE st.student_status = 'ACTIVE' AND r.error_code IS NULL
    ORDER BY st.student_id LIMIT 2)
SELECT (SELECT section_id FROM sec), min(student_id), max(student_id) FROM cand;")"

ORIG_CAP=$("${P[@]}" -c "SELECT capacity FROM academic.course_section WHERE section_id = $SEC")
TAKEN=$("${P[@]}" -c "SELECT count(*) FROM academic.enrollment WHERE section_id = $SEC AND enrollment_status IN ('ENROLLED','COMPLETED')")
"${P[@]}" -c "UPDATE academic.course_section SET capacity = $TAKEN + 1 WHERE section_id = $SEC"   # exactly one seat left

echo "Section $SEC: capacity set to $((TAKEN + 1)) with $TAKEN seats taken -> ONE seat left"
echo "Student A = $A, student B = $B"
echo

TMP=$(mktemp -d)
( "${P[@]}" <<SQL
SET search_path TO academic;
BEGIN;
SELECT to_char(clock_timestamp(), 'HH24:MI:SS.MS') || '  A: BEGIN; CALL sp_register_student(...)';
CALL sp_register_student($A, $SEC, NULL) \gset
SELECT to_char(clock_timestamp(), 'HH24:MI:SS.MS') || '  A: ' || :'p_result' || ' - transaction kept open 3 s';
SELECT pg_sleep(3);
COMMIT;
SELECT to_char(clock_timestamp(), 'HH24:MI:SS.MS') || '  A: COMMIT (row lock released)';
SQL
) > "$TMP/a" &

sleep 1
( "${P[@]}" <<SQL
SET search_path TO academic;
SELECT to_char(clock_timestamp(), 'HH24:MI:SS.MS') || '  B: CALL sp_register_student(...) - blocks on A''s row lock';
CALL sp_register_student($B, $SEC, NULL) \gset
SELECT to_char(clock_timestamp(), 'HH24:MI:SS.MS') || '  B: ' || :'p_result';
SQL
) > "$TMP/b" &
wait
cat "$TMP/a" "$TMP/b" | sed '/^$/d' | sort
rm -rf "$TMP"

echo
"${P[@]}" -F ' | ' -c "
SELECT 'Final state: capacity ' || s.capacity || ', enrolled ' ||
       (SELECT count(*) FROM academic.enrollment e WHERE e.section_id = s.section_id AND e.enrollment_status IN ('ENROLLED','COMPLETED')) ||
       ', waiting ' || (SELECT count(*) FROM academic.waitlist w WHERE w.section_id = s.section_id) ||
       '  -> never overbooked'
FROM academic.course_section s WHERE s.section_id = $SEC"

# undo the demo (waitlist first, so restoring the capacity promotes nobody)
"${P[@]}" -c "
DELETE FROM academic.waitlist WHERE section_id = $SEC AND student_id IN ($A, $B);
DELETE FROM academic.enrollment WHERE section_id = $SEC AND student_id IN ($A, $B);
UPDATE academic.course_section SET capacity = $ORIG_CAP WHERE section_id = $SEC;"
echo "(demo changes rolled back - database unchanged)"
