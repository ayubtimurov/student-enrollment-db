-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 07 - Security: roles, privileges (incl. column level), row-level security
--
--  Role model (group roles, NOLOGIN):
--    ur_registrar   academic records office - full access, runs term closing
--    ur_instructor  teaching staff - own sections only, may post grades
--    ur_student     students - own records only, registers through the API
--    ur_analyst     institutional research - aggregate views only, no personal data
--  Demo members (NOLOGIN, used by the test-suite through SET ROLE):
--    demo_registrar, demo_instructor, demo_student
--  A role is linked to a person through table user_account.
-- =============================================================================

\set ON_ERROR_STOP on
SET search_path TO academic, public;

-- -----------------------------------------------------------------------------
-- 1. Roles (cluster-wide objects: create only if missing)
-- -----------------------------------------------------------------------------
DO $$
DECLARE
    r text;
BEGIN
    FOREACH r IN ARRAY ARRAY['ur_registrar','ur_instructor','ur_student','ur_analyst',
                             'demo_registrar','demo_instructor','demo_student','demo_analyst'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', r);
        END IF;
    END LOOP;
END;
$$;

GRANT ur_registrar  TO demo_registrar;
GRANT ur_instructor TO demo_instructor;
GRANT ur_student    TO demo_student;
GRANT ur_analyst    TO demo_analyst;

-- -----------------------------------------------------------------------------
-- 2. Start from zero: nothing is public
-- -----------------------------------------------------------------------------
REVOKE ALL ON SCHEMA academic FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA academic FROM PUBLIC;
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA academic FROM PUBLIC;
GRANT USAGE ON SCHEMA academic TO ur_registrar, ur_instructor, ur_student, ur_analyst;

-- -----------------------------------------------------------------------------
-- 3. Registrar: everything, except that the audit trail is append-only
-- -----------------------------------------------------------------------------
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA academic TO ur_registrar;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON grade_audit FROM ur_registrar;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA academic TO ur_registrar;

-- -----------------------------------------------------------------------------
-- 4. Public catalogue (course offerings are not confidential)
-- -----------------------------------------------------------------------------
GRANT SELECT ON grade_scale, department, program, program_course, course, course_prerequisite,
                academic_term, classroom, course_section, section_meeting
      TO ur_instructor, ur_student, ur_analyst;
GRANT SELECT ON user_account TO ur_instructor, ur_student;

-- functions used inside policies, views and triggers
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA academic TO ur_instructor, ur_student;
REVOKE EXECUTE ON FUNCTION fn_refresh_reporting() FROM ur_instructor, ur_student;

-- -----------------------------------------------------------------------------
-- 5. Instructor privileges (rows restricted by RLS below)
-- -----------------------------------------------------------------------------
GRANT SELECT ON instructor TO ur_instructor;
GRANT SELECT (person_id, first_name, last_name, email, phone) ON person TO ur_instructor;   -- no birth dates
GRANT SELECT ON student, enrollment, waitlist, term_standing, assessment, assessment_score TO ur_instructor;
GRANT UPDATE (grade_code) ON enrollment TO ur_instructor;                                  -- column-level
GRANT INSERT, UPDATE, DELETE ON assessment, assessment_score TO ur_instructor;
GRANT SELECT ON v_section_overview, v_course_statistics, v_instructor_workload, mv_grade_distribution,
                v_course_attempt, v_transcript, v_student_gpa, v_current_course_progress,
                v_waitlist_position, v_student_profile
      TO ur_instructor;
GRANT EXECUTE ON PROCEDURE sp_compute_final_grades(integer, integer) TO ur_instructor;

-- -----------------------------------------------------------------------------
-- 6. Student privileges (rows restricted by RLS below)
-- -----------------------------------------------------------------------------
GRANT SELECT (instructor_id, dept_id, academic_rank, office, is_active) ON instructor TO ur_student;
GRANT SELECT (person_id, first_name, last_name, email) ON person TO ur_student;
GRANT SELECT ON student, enrollment, waitlist, term_standing, student_hold, degree_award,
                assessment, assessment_score
      TO ur_student;
GRANT INSERT (student_id, section_id) ON enrollment TO ur_student;       -- cannot insert a grade
GRANT UPDATE (enrollment_status, enrolled_at) ON enrollment TO ur_student;
GRANT INSERT (student_id, section_id), DELETE ON waitlist TO ur_student;
GRANT SELECT ON v_course_attempt, v_transcript, v_student_gpa, v_student_profile, v_student_schedule,
                v_unmet_core_courses, v_path_to_graduation, v_current_course_progress,
                v_waitlist_position, v_section_overview
      TO ur_student;
GRANT EXECUTE ON PROCEDURE sp_register_student(integer, integer, text),
                           sp_drop_enrollment(integer, integer, date, text),
                           sp_swap_section(integer, integer, integer, text)
      TO ur_student;

-- -----------------------------------------------------------------------------
-- 7. Analyst: aggregate (owner-rights) views only - no personal rows at all
-- -----------------------------------------------------------------------------
GRANT SELECT ON v_section_overview, v_course_statistics, v_instructor_workload, mv_grade_distribution
      TO ur_analyst;

-- -----------------------------------------------------------------------------
-- 8. Row-level security
-- -----------------------------------------------------------------------------
ALTER TABLE person           ENABLE ROW LEVEL SECURITY;
ALTER TABLE student          ENABLE ROW LEVEL SECURITY;
ALTER TABLE enrollment       ENABLE ROW LEVEL SECURITY;
ALTER TABLE waitlist         ENABLE ROW LEVEL SECURITY;
ALTER TABLE term_standing    ENABLE ROW LEVEL SECURITY;
ALTER TABLE student_hold     ENABLE ROW LEVEL SECURITY;
ALTER TABLE degree_award     ENABLE ROW LEVEL SECURITY;
ALTER TABLE assessment       ENABLE ROW LEVEL SECURITY;
ALTER TABLE assessment_score ENABLE ROW LEVEL SECURITY;

-- registrar sees and changes everything
DO $$
DECLARE
    t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['person','student','enrollment','waitlist','term_standing',
                             'student_hold','degree_award','assessment','assessment_score'] LOOP
        EXECUTE format('DROP POLICY IF EXISTS pol_registrar_all ON academic.%I', t);
        EXECUTE format('CREATE POLICY pol_registrar_all ON academic.%I FOR ALL TO ur_registrar
                        USING (true) WITH CHECK (true)', t);
    END LOOP;
END;
$$;

-- PERSON: yourself, the staff directory, and (for instructors) their students
CREATE POLICY pol_person_self ON person FOR SELECT TO ur_student, ur_instructor
    USING (person_id = fn_current_person_id());
CREATE POLICY pol_person_staff ON person FOR SELECT TO ur_student, ur_instructor
    USING (EXISTS (SELECT 1 FROM instructor i WHERE i.instructor_id = person.person_id));
CREATE POLICY pol_person_my_students ON person FOR SELECT TO ur_instructor
    USING (EXISTS (SELECT 1 FROM student s WHERE s.student_id = person.person_id));  -- filtered by STUDENT's RLS

-- STUDENT: yourself; instructors see advisees and students in their sections
CREATE POLICY pol_student_self ON student FOR SELECT TO ur_student
    USING (student_id = fn_current_person_id());
CREATE POLICY pol_student_instructor ON student FOR SELECT TO ur_instructor
    USING (advisor_id = fn_current_person_id()
           OR EXISTS (SELECT 1 FROM enrollment e WHERE e.student_id = student.student_id)); -- filtered by ENROLLMENT's RLS

-- ENROLLMENT
CREATE POLICY pol_enr_student_select ON enrollment FOR SELECT TO ur_student
    USING (student_id = fn_current_person_id());
-- Business rules are part of the policy: a direct INSERT cannot bypass them.
CREATE POLICY pol_enr_student_insert ON enrollment FOR INSERT TO ur_student
    WITH CHECK (student_id = fn_current_person_id()
                AND enrollment_status = 'ENROLLED'
                AND grade_code IS NULL
                AND (fn_registration_error(student_id, section_id)).error_code IS NULL);
CREATE POLICY pol_enr_student_update ON enrollment FOR UPDATE TO ur_student
    USING (student_id = fn_current_person_id() AND enrollment_status IN ('ENROLLED', 'DROPPED'))
    WITH CHECK (student_id = fn_current_person_id()
                AND (enrollment_status IN ('DROPPED', 'WITHDRAWN')
                     OR (enrollment_status = 'ENROLLED'
                         AND (fn_registration_error(student_id, section_id)).error_code IS NULL)));
CREATE POLICY pol_enr_instructor_select ON enrollment FOR SELECT TO ur_instructor
    USING (fn_teaches_section(section_id));
CREATE POLICY pol_enr_instructor_update ON enrollment FOR UPDATE TO ur_instructor
    USING (fn_teaches_section(section_id))
    WITH CHECK (fn_teaches_section(section_id));

-- WAITLIST
CREATE POLICY pol_wl_student_select ON waitlist FOR SELECT TO ur_student
    USING (student_id = fn_current_person_id());
CREATE POLICY pol_wl_student_insert ON waitlist FOR INSERT TO ur_student
    WITH CHECK (student_id = fn_current_person_id()
                AND (fn_registration_error(student_id, section_id)).error_code IS NULL);
CREATE POLICY pol_wl_student_delete ON waitlist FOR DELETE TO ur_student
    USING (student_id = fn_current_person_id());
CREATE POLICY pol_wl_instructor_select ON waitlist FOR SELECT TO ur_instructor
    USING (fn_teaches_section(section_id));

-- TERM_STANDING / HOLDS / DEGREES
CREATE POLICY pol_ts_student ON term_standing FOR SELECT TO ur_student
    USING (student_id = fn_current_person_id());
CREATE POLICY pol_ts_advisor ON term_standing FOR SELECT TO ur_instructor
    USING (EXISTS (SELECT 1 FROM student s
                   WHERE s.student_id = term_standing.student_id
                     AND s.advisor_id = fn_current_person_id()));
CREATE POLICY pol_hold_student ON student_hold FOR SELECT TO ur_student
    USING (student_id = fn_current_person_id());
CREATE POLICY pol_degree_student ON degree_award FOR SELECT TO ur_student
    USING (student_id = fn_current_person_id());

-- ASSESSMENTS
CREATE POLICY pol_asm_student ON assessment FOR SELECT TO ur_student
    USING (EXISTS (SELECT 1 FROM enrollment e WHERE e.section_id = assessment.section_id)); -- own enrollments only
CREATE POLICY pol_asm_instructor ON assessment FOR ALL TO ur_instructor
    USING (fn_teaches_section(section_id))
    WITH CHECK (fn_teaches_section(section_id));
CREATE POLICY pol_score_student ON assessment_score FOR SELECT TO ur_student
    USING (EXISTS (SELECT 1 FROM enrollment e WHERE e.enrollment_id = assessment_score.enrollment_id));
CREATE POLICY pol_score_instructor ON assessment_score FOR ALL TO ur_instructor
    USING (EXISTS (SELECT 1 FROM enrollment e WHERE e.enrollment_id = assessment_score.enrollment_id))
    WITH CHECK (EXISTS (SELECT 1 FROM enrollment e WHERE e.enrollment_id = assessment_score.enrollment_id));
