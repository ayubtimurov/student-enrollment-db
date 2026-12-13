-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 11 - Automated test-suite
--
--  Every test runs inside ONE transaction that is rolled back at the end, so
--  the database is left exactly as it was. Tests switch between the demo roles
--  (demo_student, demo_instructor, demo_registrar, demo_analyst) to prove that
--  the security rules hold, and check that every business rule raises the
--  documented SQLSTATE.
--  Run:  psql -d university_records -f sql/11_tests.sql
-- =============================================================================

\set ON_ERROR_STOP on
SET search_path TO academic, public;
SET client_min_messages = warning;
\pset footer off

BEGIN;

CREATE TEMP TABLE t_result (
    no       serial PRIMARY KEY,
    area     text,
    test     text,
    expected text,
    actual   text,
    passed   boolean
) ON COMMIT DROP;

-- t_expect: run a SELECT (optionally as another role) and compare its text result
CREATE FUNCTION pg_temp.t_expect(p_area text, p_test text, p_sql text, p_expected text, p_role text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_out text;
    v_err text;
BEGIN
    BEGIN
        IF p_role IS NOT NULL THEN EXECUTE format('SET LOCAL ROLE %I', p_role); END IF;
        EXECUTE p_sql INTO v_out;
        EXECUTE 'RESET ROLE';
    EXCEPTION WHEN OTHERS THEN
        v_err := SQLSTATE || ': ' || SQLERRM;
    END;
    INSERT INTO t_result (area, test, expected, actual, passed)
    VALUES (p_area, p_test, p_expected, COALESCE(v_err, v_out, 'NULL'),
            v_err IS NULL AND v_out IS NOT DISTINCT FROM p_expected);
END;
$$;

-- t_like: like t_expect but the result must match a LIKE pattern
CREATE FUNCTION pg_temp.t_like(p_area text, p_test text, p_sql text, p_pattern text, p_role text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_out text;
    v_err text;
BEGIN
    BEGIN
        IF p_role IS NOT NULL THEN EXECUTE format('SET LOCAL ROLE %I', p_role); END IF;
        EXECUTE p_sql INTO v_out;
        EXECUTE 'RESET ROLE';
    EXCEPTION WHEN OTHERS THEN
        v_err := SQLSTATE || ': ' || SQLERRM;
    END;
    INSERT INTO t_result (area, test, expected, actual, passed)
    VALUES (p_area, p_test, p_pattern, COALESCE(v_err, v_out, 'NULL'), v_err IS NULL AND v_out LIKE p_pattern);
END;
$$;

-- t_error: the statement must fail with the given SQLSTATE; its effects are undone
CREATE FUNCTION pg_temp.t_error(p_area text, p_test text, p_sql text, p_state text, p_role text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    v_state text;
    v_msg   text;
BEGIN
    BEGIN
        IF p_role IS NOT NULL THEN EXECUTE format('SET LOCAL ROLE %I', p_role); END IF;
        EXECUTE p_sql;
        RAISE EXCEPTION 'no error' USING ERRCODE = 'TS000';
    EXCEPTION WHEN OTHERS THEN
        v_state := SQLSTATE;
        v_msg   := SQLERRM;
    END;
    INSERT INTO t_result (area, test, expected, actual, passed)
    VALUES (p_area, p_test, 'error ' || p_state,
            CASE WHEN v_state = 'TS000' THEN 'no error' ELSE v_state || ': ' || v_msg END,
            v_state = p_state);
END;
$$;

-- procedure wrappers usable from dynamic SQL
CREATE FUNCTION pg_temp.reg(p_student integer, p_section integer) RETURNS text LANGUAGE plpgsql AS $$
DECLARE r text;
BEGIN
    CALL academic.sp_register_student(p_student, p_section, r);
    RETURN r;
END;
$$;
CREATE FUNCTION pg_temp.drop_(p_student integer, p_section integer, p_as_of date DEFAULT current_date)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE r text;
BEGIN
    CALL academic.sp_drop_enrollment(p_student, p_section, p_as_of, r);
    RETURN r;
END;
$$;

CREATE FUNCTION pg_temp.fg(p_section integer) RETURNS text LANGUAGE plpgsql AS $$
DECLARE n integer;
BEGIN
    CALL academic.sp_compute_final_grades(p_section, n);
    RETURN n::text;
END;
$$;

-- -----------------------------------------------------------------------------
-- Fixtures (looked up, never hard-coded, so the suite works with any data)
-- -----------------------------------------------------------------------------
SELECT person_id AS stu FROM user_account WHERE db_username = 'demo_student' \gset
SELECT person_id AS ins FROM user_account WHERE db_username = 'demo_instructor' \gset
SELECT term_id AS cur FROM academic_term WHERE term_status = 'IN_PROGRESS' \gset
SELECT term_id AS nxt FROM academic_term WHERE term_status = 'REGISTRATION_OPEN' \gset
SELECT program_id AS stu_prog FROM student WHERE student_id = :stu \gset

-- give the demo student room in the credit limit for the multi-registration tests
UPDATE program SET max_credits_per_term = 30 WHERE program_id = :stu_prog;

SELECT s.section_id AS sec_ok
FROM course_section s CROSS JOIN LATERAL fn_registration_error(:stu, s.section_id) r
WHERE s.term_id = :nxt AND r.error_code IS NULL
ORDER BY s.section_id LIMIT 1 \gset

SELECT s.section_id AS sec_prereq
FROM course_section s CROSS JOIN LATERAL fn_registration_error(:stu, s.section_id) r
WHERE s.term_id = :nxt AND r.error_code = 'UR003'
ORDER BY s.section_id LIMIT 1 \gset

SELECT s.section_id AS sec_passed
FROM course_section s CROSS JOIN LATERAL fn_registration_error(:stu, s.section_id) r
WHERE s.term_id = :nxt AND r.error_code = 'UR006'
ORDER BY s.section_id LIMIT 1 \gset

SELECT st.student_id AS grad FROM student st WHERE st.student_status = 'GRADUATED' ORDER BY 1 LIMIT 1 \gset

SELECT section_id AS old_sec FROM course_section
WHERE term_id = 1 AND section_status = 'OPEN' ORDER BY section_id LIMIT 1 \gset

-- the individual test calls return nothing useful; only the summary is printed
\o /dev/null

-- =============================================================================
-- A. Declarative integrity constraints
-- =============================================================================
SELECT pg_temp.t_error('A Integrity', 'Duplicate course code is rejected (UNIQUE)',
    $$INSERT INTO course (course_code, title, dept_id, credits) VALUES ('CS101', 'Copy', 1, 3)$$, '23505');
SELECT pg_temp.t_error('A Integrity', 'Malformed e-mail is rejected (DOMAIN email_address)',
    $$INSERT INTO person (first_name, last_name, date_of_birth, email) VALUES ('A', 'B', '2000-01-01', 'not-an-email')$$, '23514');
SELECT pg_temp.t_error('A Integrity', 'Zero-credit course is rejected (DOMAIN credit_value)',
    $$INSERT INTO course (course_code, title, dept_id, credits) VALUES ('CS999', 'Zero', 1, 0)$$, '23514');
SELECT pg_temp.t_error('A Integrity', 'Malformed course code is rejected (CHECK regex)',
    $$INSERT INTO course (course_code, title, dept_id, credits) VALUES ('cs-1', 'Bad', 1, 3)$$, '23514');
SELECT pg_temp.t_error('A Integrity', 'Term ending before it starts is rejected (CHECK)',
    $$INSERT INTO academic_term (term_year, season, start_date, end_date, add_drop_deadline, withdrawal_deadline)
      VALUES (2030, 'Summer', '2030-08-01', '2030-06-01', '2030-06-05', '2030-06-10')$$, '23514');
SELECT pg_temp.t_error('A Integrity', 'Overlapping terms are rejected (EXCLUDE constraint)',
    $$INSERT INTO academic_term (term_year, season, start_date, end_date, add_drop_deadline, withdrawal_deadline)
      VALUES (2026, 'Summer', '2026-05-01', '2026-09-30', '2026-05-10', '2026-06-30')$$, '23P01');
SELECT pg_temp.t_error('A Integrity', 'Course cannot be its own prerequisite (CHECK)',
    $$INSERT INTO course_prerequisite (course_id, prereq_course_id) VALUES (1, 1)$$, '23514');
SELECT pg_temp.t_error('A Integrity', 'Enrollment of an unknown student is rejected (FOREIGN KEY)',
    format($$INSERT INTO enrollment (student_id, section_id) VALUES (999999, %s)$$, :sec_ok), '23503');
SELECT pg_temp.t_error('A Integrity', 'Deleting a student with academic records is blocked (ON DELETE RESTRICT)',
    format($$DELETE FROM student WHERE student_id = %s$$, :stu), '23001');
SELECT pg_temp.t_error('A Integrity', 'ENROLLED row cannot carry a grade (CHECK state invariant)',
    format($$INSERT INTO enrollment (student_id, section_id, grade_code, grade_posted_at) VALUES (%s, %s, 'A', now())$$, :stu, :sec_ok), '23514');
SELECT pg_temp.t_error('A Integrity', 'Grade must reference the grade scale (FOREIGN KEY)',
    format($$UPDATE enrollment SET grade_code = 'Z'
             WHERE enrollment_id = (SELECT min(enrollment_id) FROM enrollment e JOIN course_section s USING (section_id)
                                    WHERE s.term_id = %s AND e.enrollment_status = 'ENROLLED')$$, :cur), '23503');
SELECT pg_temp.t_error('A Integrity', 'Generated column course_level cannot be written',
    $$UPDATE course SET course_level = 900 WHERE course_code = 'CS101'$$, '428C9');
SELECT pg_temp.t_error('A Integrity', 'One instructor cannot chair two departments (UNIQUE chair_id)',
    $$UPDATE department SET chair_id = (SELECT chair_id FROM department WHERE dept_code = 'CS')
      WHERE dept_code = 'MATH'$$, '23505');

-- =============================================================================
-- B. Trigger-enforced rules
-- =============================================================================
SELECT pg_temp.t_error('B Triggers', 'Prerequisite cycle is rejected (CS101 would require CS490)',
    $$INSERT INTO course_prerequisite (course_id, prereq_course_id)
      SELECT a.course_id, b.course_id FROM course a, course b WHERE a.course_code = 'CS101' AND b.course_code = 'CS490'$$, 'UR010');

-- a new section used for clash tests: same course/term as an existing in-person section, no meetings yet
SELECT s.section_id AS clash_src, s.room_id AS clash_room, s.instructor_id AS clash_instr, s.course_id AS clash_course
FROM course_section s
WHERE s.term_id = :cur AND s.room_id IS NOT NULL AND s.instructor_id IS NOT NULL AND s.section_status = 'OPEN'
ORDER BY s.section_id LIMIT 1 \gset
INSERT INTO course_section (course_id, term_id, section_number, instructor_id, room_id, capacity)
VALUES (:clash_course, :cur, '901', NULL, :clash_room, 10) RETURNING section_id AS clash_room_sec \gset
INSERT INTO course_section (course_id, term_id, section_number, instructor_id, room_id, delivery_mode, capacity)
VALUES (:clash_course, :cur, '902', :clash_instr, NULL, 'ONLINE', 10) RETURNING section_id AS clash_instr_sec \gset

SELECT pg_temp.t_error('B Triggers', 'Section larger than its room is rejected',
    format($$UPDATE course_section SET capacity = 400 WHERE section_id = %s$$, :clash_src), 'UR011');
SELECT pg_temp.t_error('B Triggers', 'Room double-booking is rejected',
    format($$INSERT INTO section_meeting (section_id, day_of_week, start_time, end_time)
             SELECT %s, day_of_week, start_time, end_time FROM section_meeting WHERE section_id = %s LIMIT 1$$,
           :clash_room_sec, :clash_src), 'UR012');
SELECT pg_temp.t_error('B Triggers', 'Instructor double-booking is rejected',
    format($$INSERT INTO section_meeting (section_id, day_of_week, start_time, end_time)
             SELECT %s, day_of_week, start_time, end_time FROM section_meeting WHERE section_id = %s LIMIT 1$$,
           :clash_instr_sec, :clash_src), 'UR012');
SELECT pg_temp.t_expect('B Triggers', 'Non-overlapping meeting in the same room is accepted',
    format($$WITH i AS (INSERT INTO section_meeting (section_id, day_of_week, start_time, end_time)
                        VALUES (%s, 6, '09:00', '10:00') RETURNING 1) SELECT count(*)::text FROM i$$, :clash_room_sec), '1');

SELECT section_id AS asm_sec FROM assessment WHERE section_id IN (
    SELECT section_id FROM course_section WHERE term_id = :cur) GROUP BY section_id HAVING sum(weight_percent) = 100
ORDER BY section_id LIMIT 1 \gset
SELECT pg_temp.t_error('B Triggers', 'Assessment weights above 100 % are rejected',
    format($$INSERT INTO assessment (section_id, title, assessment_type, weight_percent) VALUES (%s, 'Extra quiz', 'QUIZ', 5)$$, :asm_sec), 'UR030');
SELECT pg_temp.t_error('B Triggers', 'Score above the maximum is rejected',
    format($$UPDATE assessment_score SET score = 1000 WHERE (assessment_id, enrollment_id) =
             (SELECT assessment_id, enrollment_id FROM assessment_score sc JOIN assessment a USING (assessment_id)
              WHERE a.section_id = %s LIMIT 1)$$, :asm_sec), 'UR031');
SELECT pg_temp.t_error('B Triggers', 'COMPLETED cannot be set without posting a grade (state machine)',
    format($$UPDATE enrollment SET enrollment_status = 'COMPLETED'
             WHERE enrollment_id = (SELECT min(enrollment_id) FROM enrollment e JOIN course_section s USING (section_id)
                                    WHERE s.term_id = %s AND e.enrollment_status = 'ENROLLED')$$, :cur), 'UR023');
SELECT pg_temp.t_error('B Triggers', 'Grades cannot be posted before the term starts',
    format($$UPDATE enrollment SET grade_code = 'A'
             WHERE enrollment_id = (SELECT min(enrollment_id) FROM enrollment e JOIN course_section s USING (section_id)
                                    WHERE s.term_id = %s AND e.enrollment_status = 'ENROLLED')$$, :nxt), 'UR024');
SELECT pg_temp.t_error('B Triggers', 'Pass/fail enrollment cannot receive a letter grade',
    format($$UPDATE enrollment SET grade_code = 'A'
             WHERE enrollment_id = (SELECT min(enrollment_id) FROM enrollment e JOIN course_section s USING (section_id)
                                    WHERE s.term_id = %s AND e.grading_basis = 'PASS_FAIL' AND e.enrollment_status = 'ENROLLED')$$, :cur), '23514');

-- =============================================================================
-- C. Registration rules (executed AS demo_student unless stated otherwise)
-- =============================================================================
SELECT pg_temp.t_like('C Registration', 'Eligible student registers through sp_register_student',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_ok), 'ENROLLED in %', 'demo_student');
SELECT pg_temp.t_error('C Registration', 'Registering twice for the same section is rejected',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_ok), 'UR007', 'demo_student');
SELECT pg_temp.t_error('C Registration', 'Missing prerequisite is rejected',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_prereq), 'UR003', 'demo_student');
SELECT pg_temp.t_error('C Registration', 'Course already passed with C or better is rejected',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_passed), 'UR006', 'demo_student');
SELECT pg_temp.t_error('C Registration', 'A student cannot register somebody else',
    format('SELECT pg_temp.reg(%s, %s)', :grad, :sec_ok), 'UR050', 'demo_student');
SELECT pg_temp.t_error('C Registration', 'Direct INSERT that bypasses the procedure is stopped by the RLS policy',
    format($$INSERT INTO enrollment (student_id, section_id) VALUES (%s, %s)$$, :stu, :sec_prereq), '42501', 'demo_student');

-- timetable clash: an online section at exactly the time of the section just taken
INSERT INTO course_section (course_id, term_id, section_number, delivery_mode, capacity)
SELECT c.course_id, :nxt, '903', 'ONLINE', 20
FROM course c
WHERE c.course_level <= 200
  AND NOT EXISTS (SELECT 1 FROM course_prerequisite p WHERE p.course_id = c.course_id)
  AND NOT EXISTS (SELECT 1 FROM enrollment e JOIN course_section s USING (section_id)
                  WHERE e.student_id = :stu AND s.course_id = c.course_id)
ORDER BY c.course_id LIMIT 1
RETURNING section_id AS sec_clash \gset
INSERT INTO section_meeting (section_id, day_of_week, start_time, end_time)
SELECT :sec_clash, day_of_week, start_time, end_time FROM section_meeting WHERE section_id = :sec_ok;
SELECT pg_temp.t_error('C Registration', 'Timetable clash with an enrolled section is rejected',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_clash), 'UR002', 'demo_student');

-- second section of the same course
INSERT INTO course_section (course_id, term_id, section_number, delivery_mode, capacity)
SELECT course_id, :nxt, '904', 'ONLINE', 20 FROM course_section WHERE section_id = :sec_ok
RETURNING section_id AS sec_same_course \gset
SELECT pg_temp.t_error('C Registration', 'Two sections of the same course in one term are rejected',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_same_course), 'UR022', 'demo_student');

-- a second fully eligible section with at least one student and no waiting list
SELECT s.section_id AS sec_ok2
FROM course_section s CROSS JOIN LATERAL fn_registration_error(:stu, s.section_id) r
WHERE s.term_id = :nxt AND r.error_code IS NULL AND s.section_id NOT IN (:sec_clash, :sec_same_course)
  AND EXISTS (SELECT 1 FROM enrollment e WHERE e.section_id = s.section_id AND e.enrollment_status = 'ENROLLED')
  AND NOT EXISTS (SELECT 1 FROM waitlist w WHERE w.section_id = s.section_id)
ORDER BY s.section_id LIMIT 1 \gset

-- holds
INSERT INTO student_hold (student_id, hold_type, reason) VALUES (:stu, 'FINANCIAL', 'Test hold') RETURNING hold_id AS hold \gset
SELECT pg_temp.t_error('C Registration', 'Active hold blocks registration',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_ok2), 'UR004', 'demo_student');
UPDATE student_hold SET released_on = current_date WHERE hold_id = :hold;

-- credit limit
UPDATE program SET max_credits_per_term = fn_term_credit_load(:stu, :nxt::smallint) WHERE program_id = :stu_prog;
SELECT pg_temp.t_error('C Registration', 'Credit limit per term is enforced',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_ok2), 'UR005', 'demo_student');
UPDATE program SET max_credits_per_term = 30 WHERE program_id = :stu_prog;

SELECT pg_temp.t_error('C Registration', 'Graduated (inactive) student cannot register',
    format('SELECT pg_temp.reg(%s, %s)', :grad, :sec_ok), 'UR009');
SELECT pg_temp.t_error('C Registration', 'Registration in a completed term is rejected',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :old_sec), 'UR008');

-- full section -> waiting list -> automatic promotion
UPDATE course_section s SET capacity = GREATEST(1, (SELECT count(*) FROM enrollment e
                                                    WHERE e.section_id = s.section_id AND e.enrollment_status = 'ENROLLED'))
WHERE s.section_id = :sec_ok2;
SELECT student_id AS other FROM enrollment WHERE section_id = :sec_ok2 AND enrollment_status = 'ENROLLED'
ORDER BY enrollment_id LIMIT 1 \gset
SELECT pg_temp.t_like('C Registration', 'Full section puts the student on the waiting list',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_ok2), 'WAITLISTED % (position 1)', 'demo_student');
SELECT pg_temp.t_expect('C Registration', 'Waiting student cannot see other students'' queue entries (RLS)',
    $$SELECT count(*)::text FROM waitlist WHERE student_id <> fn_current_person_id()$$, '0', 'demo_student');
SELECT pg_temp.t_like('C Registration', 'Registrar drops another student from the full section',
    format('SELECT pg_temp.drop_(%s, %s)', :other, :sec_ok2), 'DROPPED%', 'demo_registrar');
SELECT pg_temp.t_expect('C Registration', 'Freed seat went to the head of the waiting list (trigger)',
    format($$SELECT enrollment_status FROM enrollment WHERE student_id = %s AND section_id = %s$$, :stu, :sec_ok2), 'ENROLLED');
SELECT pg_temp.t_expect('C Registration', 'Promoted student left the waiting list',
    format($$SELECT count(*)::text FROM waitlist WHERE student_id = %s AND section_id = %s$$, :stu, :sec_ok2), '0');

-- capacity increase promotes from an existing waiting list
SELECT section_id AS wl_sec, count(*) AS wl_before FROM waitlist GROUP BY section_id ORDER BY count(*) DESC, section_id LIMIT 1 \gset
UPDATE course_section SET capacity = capacity + 2 WHERE section_id = :wl_sec;
SELECT pg_temp.t_expect('C Registration', 'Raising capacity by 2 promotes 2 waiting students',
    format($$SELECT (%s - count(*))::text FROM waitlist WHERE section_id = %s$$, :wl_before, :wl_sec), '2');

-- drop and re-register
SELECT pg_temp.t_like('C Registration', 'Student drops a course while registration is open',
    format('SELECT pg_temp.drop_(%s, %s)', :stu, :sec_ok), 'DROPPED%', 'demo_student');
SELECT pg_temp.t_like('C Registration', 'Dropped registration can be re-activated',
    format('SELECT pg_temp.reg(%s, %s)', :stu, :sec_ok), 'ENROLLED in %', 'demo_student');

-- atomic swap that fails: original registration must survive
UPDATE course_section s SET capacity = GREATEST(1, (SELECT count(*) FROM enrollment e
                                                    WHERE e.section_id = s.section_id AND e.enrollment_status = 'ENROLLED'))
WHERE s.section_id = :sec_same_course;
INSERT INTO enrollment (student_id, section_id)
SELECT st.student_id, :sec_same_course FROM student st
WHERE st.student_status = 'ACTIVE' AND st.student_id <> :stu
  AND NOT EXISTS (SELECT 1 FROM enrollment e JOIN course_section s USING (section_id)
                  WHERE e.student_id = st.student_id AND s.term_id = :nxt
                    AND s.course_id = (SELECT course_id FROM course_section WHERE section_id = :sec_ok))
ORDER BY st.student_id LIMIT 1;
SELECT pg_temp.t_error('C Registration', 'Swap into a full section fails as a whole (atomicity)',
    format($$CALL sp_swap_section(%s, %s, %s, NULL)$$, :stu, :sec_ok, :sec_same_course), 'UR001');
SELECT pg_temp.t_expect('C Registration', 'After the failed swap the original registration is intact',
    format($$SELECT enrollment_status FROM enrollment WHERE student_id = %s AND section_id = %s$$, :stu, :sec_ok), 'ENROLLED');

SELECT pg_temp.t_expect('C Registration', 'Cancelling a section releases its students',
    format($$WITH c AS (UPDATE course_section SET section_status = 'CANCELLED' WHERE section_id = %s RETURNING 1)
             SELECT count(*)::text FROM c$$, :sec_ok2), '1');
SELECT pg_temp.t_expect('C Registration', '... and every registration of the cancelled section is DROPPED',
    format($$SELECT count(*)::text FROM enrollment WHERE section_id = %s AND enrollment_status = 'ENROLLED'$$, :sec_ok2), '0');

-- =============================================================================
-- D. Grades, records and academic rules
-- =============================================================================
SELECT e.enrollment_id AS own_enr, e.section_id AS own_sec
FROM enrollment e JOIN course_section s USING (section_id)
WHERE s.instructor_id = :ins AND s.term_id = :cur AND e.enrollment_status = 'ENROLLED' AND e.grading_basis = 'GRADED'
ORDER BY e.enrollment_id LIMIT 1 \gset
SELECT e.enrollment_id AS foreign_enr
FROM enrollment e JOIN course_section s USING (section_id)
WHERE s.instructor_id <> :ins AND s.term_id = :cur AND e.enrollment_status = 'ENROLLED' AND e.grading_basis = 'GRADED'
ORDER BY e.enrollment_id LIMIT 1 \gset

SELECT pg_temp.t_expect('D Grades', 'Instructor posts a grade in a section they teach',
    format($$WITH u AS (UPDATE enrollment SET grade_code = 'B+' WHERE enrollment_id = %s RETURNING enrollment_status)
             SELECT enrollment_status FROM u$$, :own_enr), 'COMPLETED', 'demo_instructor');
SELECT pg_temp.t_expect('D Grades', 'Grade posting is written to the audit trail with the actor',
    format($$SELECT changed_by || ':' || COALESCE(old_grade, '-') || '->' || new_grade FROM grade_audit
             WHERE enrollment_id = %s ORDER BY audit_id DESC LIMIT 1$$, :own_enr), 'demo_instructor:-->B+');
SELECT pg_temp.t_expect('D Grades', 'Instructor cannot grade a section taught by someone else (RLS: 0 rows)',
    format($$WITH u AS (UPDATE enrollment SET grade_code = 'A' WHERE enrollment_id = %s RETURNING 1)
             SELECT count(*)::text FROM u$$, :foreign_enr), '0', 'demo_instructor');
SELECT pg_temp.t_error('D Grades', 'Instructor cannot change other columns (column privilege)',
    format($$UPDATE enrollment SET grading_basis = 'PASS_FAIL' WHERE enrollment_id = %s$$, :own_enr), '42501', 'demo_instructor');
SELECT pg_temp.t_error('D Grades', 'Student cannot change a grade (no column privilege)',
    format($$UPDATE enrollment SET grade_code = 'A' WHERE student_id = %s$$, :stu), '42501', 'demo_student');
SELECT pg_temp.t_error('D Grades', 'Student cannot withdraw after the withdrawal deadline',
    format($$SELECT pg_temp.drop_(%s, (SELECT e.section_id FROM enrollment e JOIN course_section s USING (section_id)
              WHERE e.student_id = %s AND s.term_id = %s AND e.enrollment_status = 'ENROLLED' LIMIT 1))$$, :stu, :stu, :cur),
    'UR023', 'demo_student');

SELECT e.section_id AS w_sec FROM enrollment e JOIN course_section s USING (section_id)
WHERE e.student_id = :stu AND s.term_id = :cur AND e.enrollment_status = 'ENROLLED' ORDER BY e.section_id LIMIT 1 \gset
SELECT withdrawal_deadline AS w_date FROM academic_term WHERE term_id = :cur \gset
SELECT pg_temp.t_like('D Grades', 'Registrar records a withdrawal before the deadline (back-dated)',
    format($$SELECT pg_temp.drop_(%s, %s, '%s')$$, :stu, :w_sec, :'w_date'), 'WITHDRAWN%', 'demo_registrar');
SELECT pg_temp.t_expect('D Grades', 'Withdrawal records grade W automatically',
    format($$SELECT grade_code FROM enrollment WHERE student_id = %s AND section_id = %s$$, :stu, :w_sec), 'W');

-- final grades from weighted assessments
SELECT section_id AS fg_sec FROM course_section s
WHERE s.term_id = :cur AND s.instructor_id = :ins
  AND EXISTS (SELECT 1 FROM enrollment e WHERE e.section_id = s.section_id AND e.enrollment_status = 'ENROLLED')
ORDER BY section_id DESC LIMIT 1 \gset
INSERT INTO assessment_score (assessment_id, enrollment_id, score)
SELECT a.assessment_id, e.enrollment_id, round(a.max_score * (0.55 + (e.enrollment_id % 45) / 100.0), 1)
FROM assessment a JOIN enrollment e ON e.section_id = a.section_id AND e.enrollment_status = 'ENROLLED'
WHERE a.section_id = :fg_sec
ON CONFLICT DO NOTHING;
SELECT count(*) AS fg_n FROM enrollment WHERE section_id = :fg_sec AND enrollment_status = 'ENROLLED' \gset
SELECT pg_temp.t_expect('D Grades', 'Instructor computes final grades of a section from weighted scores',
    format($$SELECT pg_temp.fg(%s)$$, :fg_sec), :'fg_n', 'demo_instructor');
SELECT pg_temp.t_expect('D Grades', 'Every computed letter matches the grade scale for the weighted percentage',
    format($$SELECT count(*)::text FROM enrollment e WHERE e.section_id = %s AND e.grading_basis = 'GRADED'
             AND e.enrollment_id <> %s
             AND e.enrollment_status = 'COMPLETED' AND e.grade_code <> fn_letter_grade(fn_final_percent(e.enrollment_id))$$,
           :fg_sec, :own_enr), '0');

-- closed-term grade change
SELECT a.enrollment_id AS closed_enr, a.student_id AS closed_stu
FROM v_course_attempt a WHERE a.grade_code = 'C' AND a.counts_in_cgpa
  AND a.student_id NOT IN (SELECT e.student_id FROM enrollment e WHERE e.enrollment_id = :own_enr)
ORDER BY a.enrollment_id LIMIT 1 \gset
SELECT pg_temp.t_error('D Grades', 'Changing a grade in a closed term without a reason is rejected',
    format($$UPDATE enrollment SET grade_code = 'B' WHERE enrollment_id = %s$$, :closed_enr), 'UR025');
SET LOCAL app.grade_change_reason = 'Re-marking after appeal';
SELECT fn_cumulative_gpa(:closed_stu) AS gpa_before \gset
SELECT pg_temp.t_expect('D Grades', 'With a reason the change succeeds and is audited',
    format($$WITH u AS (UPDATE enrollment SET grade_code = 'A' WHERE enrollment_id = %s RETURNING 1)
             SELECT (SELECT count(*) FROM u)::text$$, :closed_enr), '1');
SELECT pg_temp.t_expect('D Grades', 'Audit row stores the reason',
    format($$SELECT reason FROM grade_audit WHERE enrollment_id = %s ORDER BY audit_id DESC LIMIT 1$$, :closed_enr),
    'Re-marking after appeal');
SELECT pg_temp.t_expect('D Grades', 'Official standing record was recomputed after the change',
    format($$SELECT (cumulative_gpa = fn_cumulative_gpa(%s, ts.term_id))::text FROM term_standing ts JOIN academic_term t USING (term_id)
             WHERE ts.student_id = %s ORDER BY t.start_date DESC LIMIT 1$$, :closed_stu, :closed_stu), 'true');
SELECT pg_temp.t_expect('D Grades', 'Cumulative GPA went up after C -> A',
    format($$SELECT (fn_cumulative_gpa(%s) > %s)::text$$, :closed_stu, :gpa_before), 'true');
RESET app.grade_change_reason;

-- GPA replacement for repeated courses
SELECT a.student_id AS rep_stu FROM v_course_attempt a
WHERE a.counts_in_gpa AND NOT a.counts_in_cgpa ORDER BY a.student_id LIMIT 1 \gset
SELECT pg_temp.t_expect('D Grades', 'Repeated course: only the latest attempt counts in the GPA',
    format($$SELECT (fn_cumulative_gpa(%s) = round(sum(grade_points * credits) / sum(credits), 2))::text
             FROM v_course_attempt WHERE student_id = %s AND counts_in_cgpa$$, :rep_stu, :rep_stu), 'true');

-- degree rules
SELECT st.student_id AS junior FROM student st WHERE st.student_status = 'ACTIVE' AND st.admit_term_id = :cur ORDER BY 1 LIMIT 1 \gset
SELECT pg_temp.t_error('D Grades', 'Degree cannot be awarded when requirements are not met',
    format($$CALL sp_award_degree(%s, 8::smallint)$$, :junior), 'UR040');
SELECT pg_temp.t_expect('D Grades', 'Every awarded degree passes the degree audit',
    $$SELECT count(*)::text FROM degree_award da CROSS JOIN LATERAL fn_degree_audit(da.student_id) a WHERE NOT a.is_met$$, '0');

-- term closing
SELECT pg_temp.t_error('D Grades', 'A term with ungraded registrations cannot be closed',
    format($$CALL sp_close_term(%s::smallint)$$, :cur), 'UR041');
SELECT pg_temp.t_error('D Grades', 'Instructors have no EXECUTE privilege on sp_close_term',
    format($$CALL sp_close_term(%s::smallint, true)$$, :cur), '42501', 'demo_instructor');
GRANT EXECUTE ON PROCEDURE sp_award_degree(integer, smallint) TO ur_instructor;   -- simulate a mistaken grant
SELECT pg_temp.t_error('D Grades', 'Even with a mistaken EXECUTE grant, sp_award_degree refuses non-registrars',
    format($$CALL sp_award_degree(%s, 8::smallint)$$, :junior), 'UR050', 'demo_instructor');
REVOKE EXECUTE ON PROCEDURE sp_award_degree(integer, smallint) FROM ur_instructor;

-- =============================================================================
-- E. Security (roles, column privileges, row-level security)
-- =============================================================================
SELECT count(*) AS own_count FROM enrollment WHERE student_id = :stu \gset
SELECT pg_temp.t_expect('E Security', 'Student sees exactly their own enrollments (RLS)',
    $$SELECT count(*)::text FROM enrollment$$, :'own_count', 'demo_student');
SELECT pg_temp.t_expect('E Security', 'Student sees only one student row: their own',
    $$SELECT count(*)::text FROM student$$, '1', 'demo_student');
SELECT pg_temp.t_error('E Security', 'Student cannot read birth dates (column privilege)',
    $$SELECT date_of_birth FROM person$$, '42501', 'demo_student');
SELECT pg_temp.t_expect('E Security', 'Student transcript view returns only own lines (security_invoker view)',
    $$SELECT count(DISTINCT student_id)::text FROM v_transcript$$, '1', 'demo_student');
SELECT count(*) AS ins_visible FROM student st
WHERE st.advisor_id = :ins
   OR EXISTS (SELECT 1 FROM enrollment e JOIN course_section s USING (section_id)
              WHERE e.student_id = st.student_id AND s.instructor_id = :ins) \gset
SELECT pg_temp.t_expect('E Security', 'Instructor sees exactly the students of own sections and advisees (RLS)',
    $$SELECT count(*)::text FROM student$$, :'ins_visible', 'demo_instructor');
SELECT pg_temp.t_error('E Security', 'Analyst cannot read personal enrollment rows',
    $$SELECT count(*) FROM enrollment$$, '42501', 'demo_analyst');
SELECT count(*) AS n_courses FROM course \gset
SELECT pg_temp.t_expect('E Security', 'Analyst can read the aggregate statistics view',
    $$SELECT count(*)::text FROM v_course_statistics$$, :'n_courses', 'demo_analyst');
SELECT pg_temp.t_error('E Security', 'Nobody can rewrite the grade audit trail - not even the registrar',
    $$DELETE FROM grade_audit$$, '42501', 'demo_registrar');
SELECT pg_temp.t_error('E Security', 'Audit writer refuses to run outside a trigger',
    $$SELECT fn_write_grade_audit(1, 'A', 'B', 'me')$$, 'UR050');

-- =============================================================================
-- F. Whole-database consistency assertions
-- =============================================================================
SELECT pg_temp.t_expect('F Consistency', 'No section holds more students than its capacity',
    $$SELECT count(*)::text FROM v_section_overview WHERE enrolled > capacity AND section_status <> 'CANCELLED'$$, '0');
SELECT pg_temp.t_expect('F Consistency', 'No student has two overlapping classes in a term',
    $$SELECT count(*)::text FROM enrollment e1
      JOIN course_section s1 ON s1.section_id = e1.section_id JOIN section_meeting m1 ON m1.section_id = s1.section_id
      JOIN enrollment e2 ON e2.student_id = e1.student_id AND e2.enrollment_id > e1.enrollment_id
      JOIN course_section s2 ON s2.section_id = e2.section_id AND s2.term_id = s1.term_id
      JOIN section_meeting m2 ON m2.section_id = s2.section_id AND m2.day_of_week = m1.day_of_week
       AND m1.start_time < m2.end_time AND m2.start_time < m1.end_time
      WHERE e1.enrollment_status IN ('ENROLLED','COMPLETED') AND e2.enrollment_status IN ('ENROLLED','COMPLETED')$$, '0');
SELECT pg_temp.t_expect('F Consistency', 'Stored standing equals a fresh recomputation for every record',
    $$SELECT count(*)::text FROM term_standing ts
      CROSS JOIN LATERAL fn_compute_term_standing(ts.student_id, ts.term_id) r
      WHERE (ts.term_gpa, ts.cumulative_gpa, ts.cumulative_credits, ts.standing)
            IS DISTINCT FROM (r.term_gpa, r.cumulative_gpa, r.cumulative_credits, r.standing)$$, '0');
SELECT pg_temp.t_expect('F Consistency', 'GPA function and set-based view agree for all students',
    $$SELECT count(*)::text FROM v_student_gpa g WHERE g.cumulative_gpa IS DISTINCT FROM fn_cumulative_gpa(g.student_id)$$, '0');
SELECT pg_temp.t_expect('F Consistency', 'Suspended students have no registrations after their suspension',
    $$SELECT count(*)::text FROM student st
      JOIN term_standing ts ON ts.student_id = st.student_id AND ts.standing = 'SUSPENSION'
      JOIN academic_term t0 ON t0.term_id = ts.term_id
      JOIN enrollment e ON e.student_id = st.student_id
      JOIN course_section s ON s.section_id = e.section_id
      JOIN academic_term t1 ON t1.term_id = s.term_id AND t1.start_date > t0.start_date
      WHERE st.student_status = 'SUSPENDED'$$, '0');
SELECT pg_temp.t_expect('F Consistency', 'Graduates have no registrations after their award term',
    $$SELECT count(*)::text FROM degree_award da JOIN academic_term t0 ON t0.term_id = da.term_id
      JOIN enrollment e ON e.student_id = da.student_id JOIN course_section s ON s.section_id = e.section_id
      JOIN academic_term t1 ON t1.term_id = s.term_id AND t1.start_date > t0.start_date$$, '0');
SELECT pg_temp.t_expect('F Consistency', 'No waiting-list entry for a section the student is enrolled in',
    $$SELECT count(*)::text FROM waitlist w JOIN enrollment e USING (student_id, section_id)
      WHERE e.enrollment_status = 'ENROLLED'$$, '0');
SELECT pg_temp.t_expect('F Consistency', 'Completed terms contain no ungraded registrations',
    $$SELECT count(*)::text FROM enrollment e JOIN course_section s USING (section_id) JOIN academic_term t USING (term_id)
      WHERE t.term_status = 'COMPLETED' AND e.enrollment_status = 'ENROLLED'$$, '0');

-- -----------------------------------------------------------------------------
-- Report
-- -----------------------------------------------------------------------------
\o
\echo
\echo '=================================== TEST RESULTS ==================================='
SELECT no, area, test, CASE WHEN passed THEN 'PASS' ELSE 'FAIL' END AS result
FROM t_result ORDER BY no;

\echo
SELECT count(*) AS tests, count(*) FILTER (WHERE passed) AS passed, count(*) FILTER (WHERE NOT passed) AS failed
FROM t_result;

\echo 'Details of failed tests (empty = all passed):'
SELECT no, test, expected, actual FROM t_result WHERE NOT passed ORDER BY no;

ROLLBACK;
