-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 04 - Stored procedures (the transactional API of the system)
-- =============================================================================

\set ON_ERROR_STOP on
SET search_path TO academic, public;

-- -----------------------------------------------------------------------------
-- P1. Register a student in a section (or put him/her on the waiting list)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_register_student(
    p_student_id integer,
    p_section_id integer,
    INOUT p_result text DEFAULT NULL)
LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_err   record;
    v_label text;
BEGIN
    IF NOT fn_is_registrar() AND p_student_id IS DISTINCT FROM fn_current_person_id() THEN
        RAISE EXCEPTION 'Not authorised to register student %', p_student_id USING ERRCODE = 'UR050';
    END IF;

    SELECT * INTO v_err FROM fn_registration_error(p_student_id, p_section_id);
    IF v_err.error_code IS NOT NULL THEN
        RAISE EXCEPTION '%', v_err.error_message USING ERRCODE = v_err.error_code;
    END IF;

    SELECT c.course_code || '-' || s.section_number || ' ' || t.term_code INTO v_label
      FROM course_section s
      JOIN course c        ON c.course_id = s.course_id
      JOIN academic_term t ON t.term_id   = s.term_id
     WHERE s.section_id = p_section_id;

    BEGIN
        -- The BEFORE trigger locks the section row and enforces capacity
        -- atomically, so two concurrent calls can never overbook a section.
        INSERT INTO enrollment (student_id, section_id)
        VALUES (p_student_id, p_section_id)
        ON CONFLICT (student_id, section_id) DO UPDATE
           SET enrollment_status = 'ENROLLED', enrolled_at = now()
         WHERE enrollment.enrollment_status = 'DROPPED';
        p_result := 'ENROLLED in ' || v_label;
    EXCEPTION WHEN SQLSTATE 'UR001' THEN
        INSERT INTO waitlist (student_id, section_id) VALUES (p_student_id, p_section_id);
        p_result := format('WAITLISTED for %s (position %s)', v_label,
                           fn_waitlist_position(p_student_id, p_section_id));
    END;
END;
$$;
COMMENT ON PROCEDURE sp_register_student(integer, integer, text) IS
    'Checks all registration rules, then enrolls the student or adds him/her to the FIFO waiting list';

-- -----------------------------------------------------------------------------
-- P2. Drop / withdraw (or leave the waiting list)
--     before the add/drop deadline  -> DROPPED (nothing on the transcript)
--     before the withdrawal deadline -> WITHDRAWN (grade W on the transcript)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_drop_enrollment(
    p_student_id integer,
    p_section_id integer,
    p_as_of      date DEFAULT current_date,
    INOUT p_result text DEFAULT NULL)
LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v      record;
    v_date date := p_as_of;
BEGIN
    IF NOT fn_is_registrar() THEN
        IF p_student_id IS DISTINCT FROM fn_current_person_id() THEN
            RAISE EXCEPTION 'Not authorised to drop for student %', p_student_id USING ERRCODE = 'UR050';
        END IF;
        v_date := current_date;          -- only the registrar may back-date
    END IF;

    DELETE FROM waitlist WHERE student_id = p_student_id AND section_id = p_section_id;
    IF FOUND THEN
        p_result := 'Removed from the waiting list';
        RETURN;
    END IF;

    SELECT e.enrollment_status, t.term_status, t.add_drop_deadline, t.withdrawal_deadline
      INTO v
      FROM enrollment e
      JOIN course_section s ON s.section_id = e.section_id
      JOIN academic_term  t ON t.term_id    = s.term_id
     WHERE e.student_id = p_student_id AND e.section_id = p_section_id;

    IF NOT FOUND OR v.enrollment_status <> 'ENROLLED' THEN
        RAISE EXCEPTION 'Student % has no active registration in section %', p_student_id, p_section_id
              USING ERRCODE = 'UR023';
    END IF;

    IF v.term_status IN ('PLANNED', 'REGISTRATION_OPEN') OR v_date <= v.add_drop_deadline THEN
        UPDATE enrollment SET enrollment_status = 'DROPPED'
         WHERE student_id = p_student_id AND section_id = p_section_id;
        p_result := 'DROPPED (no transcript entry)';
    ELSIF v.term_status = 'IN_PROGRESS' AND v_date <= v.withdrawal_deadline THEN
        UPDATE enrollment SET enrollment_status = 'WITHDRAWN'
         WHERE student_id = p_student_id AND section_id = p_section_id;
        p_result := 'WITHDRAWN (grade W recorded)';
    ELSE
        RAISE EXCEPTION 'The withdrawal deadline (%) has passed', v.withdrawal_deadline USING ERRCODE = 'UR023';
    END IF;
END;
$$;

-- -----------------------------------------------------------------------------
-- P3. Atomic section swap: drop A and take B, or change nothing at all
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_swap_section(
    p_student_id     integer,
    p_from_section   integer,
    p_to_section     integer,
    INOUT p_result   text DEFAULT NULL)
LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_msg text;
BEGIN
    -- Both steps run in the caller's transaction: if the registration fails,
    -- the exception propagates and the drop is rolled back as well (atomicity).
    CALL sp_drop_enrollment(p_student_id, p_from_section, current_date, v_msg);
    CALL sp_register_student(p_student_id, p_to_section, v_msg);
    IF v_msg LIKE 'WAITLISTED%' THEN
        RAISE EXCEPTION 'Target section % is full - swap cancelled, original registration kept', p_to_section
              USING ERRCODE = 'UR001';
    END IF;
    p_result := v_msg;
END;
$$;

-- -----------------------------------------------------------------------------
-- P4. Compute final grades of a section from its weighted assessments
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_compute_final_grades(
    p_section_id integer,
    INOUT p_graded integer DEFAULT NULL)
LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_total  numeric;
    v_status text;
    r        record;
    v_pct    numeric;
BEGIN
    IF NOT fn_is_registrar() AND NOT fn_teaches_section(p_section_id) THEN
        RAISE EXCEPTION 'Only the instructor of section % or the registrar may compute its grades', p_section_id
              USING ERRCODE = 'UR050';
    END IF;

    SELECT t.term_status INTO v_status
      FROM course_section s JOIN academic_term t ON t.term_id = s.term_id
     WHERE s.section_id = p_section_id;
    IF v_status NOT IN ('IN_PROGRESS', 'GRADING') THEN
        RAISE EXCEPTION 'Final grades can only be computed while the term is in progress or grading (now %)', v_status
              USING ERRCODE = 'UR024';
    END IF;

    SELECT COALESCE(sum(weight_percent), 0) INTO v_total FROM assessment WHERE section_id = p_section_id;
    IF v_total <> 100 THEN
        RAISE EXCEPTION 'Assessment weights of section % total % %%, they must total 100 %%', p_section_id, v_total
              USING ERRCODE = 'UR030';
    END IF;

    p_graded := 0;
    FOR r IN SELECT enrollment_id, grading_basis FROM enrollment
             WHERE section_id = p_section_id AND enrollment_status = 'ENROLLED'
             ORDER BY enrollment_id
    LOOP
        v_pct := fn_final_percent(r.enrollment_id);
        UPDATE enrollment
           SET grade_code = CASE WHEN r.grading_basis = 'PASS_FAIL'
                                 THEN CASE WHEN v_pct >= 60 THEN 'P' ELSE 'NP' END
                                 ELSE fn_letter_grade(v_pct) END
         WHERE enrollment_id = r.enrollment_id;
        p_graded := p_graded + 1;
    END LOOP;
END;
$$;

-- -----------------------------------------------------------------------------
-- P5. Close a term: finalise grades, write the official standing snapshot,
--     suspend students where required, refresh reporting data
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_refresh_reporting()
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = academic, pg_temp
AS $$
BEGIN
    REFRESH MATERIALIZED VIEW mv_grade_distribution;
END;
$$;

CREATE OR REPLACE PROCEDURE sp_close_term(
    p_term_id            smallint,
    p_assign_incomplete  boolean DEFAULT false)
LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_term       record;
    v_ungraded   integer;
    v_students   integer;
    v_suspended  integer;
BEGIN
    IF NOT fn_is_registrar() THEN
        RAISE EXCEPTION 'Only the registrar may close a term' USING ERRCODE = 'UR050';
    END IF;

    SELECT * INTO v_term FROM academic_term WHERE term_id = p_term_id FOR UPDATE;
    IF NOT FOUND OR v_term.term_status NOT IN ('IN_PROGRESS', 'GRADING') THEN
        RAISE EXCEPTION 'Term % cannot be closed (status %)', p_term_id, v_term.term_status USING ERRCODE = 'UR041';
    END IF;

    SELECT count(*) INTO v_ungraded
      FROM enrollment e JOIN course_section s ON s.section_id = e.section_id
     WHERE s.term_id = p_term_id AND e.enrollment_status = 'ENROLLED';
    IF v_ungraded > 0 THEN
        IF NOT p_assign_incomplete THEN
            RAISE EXCEPTION '% enrollment(s) in % have no grade yet', v_ungraded, v_term.term_code
                  USING ERRCODE = 'UR041',
                        HINT = 'Post the missing grades or call with p_assign_incomplete => true';
        END IF;
        UPDATE enrollment e SET grade_code = 'I'
          FROM course_section s
         WHERE s.section_id = e.section_id AND s.term_id = p_term_id AND e.enrollment_status = 'ENROLLED';
    END IF;

    INSERT INTO term_standing
    SELECT r.*
      FROM (SELECT DISTINCT e.student_id
              FROM enrollment e JOIN course_section s ON s.section_id = e.section_id
             WHERE s.term_id = p_term_id AND e.enrollment_status IN ('COMPLETED', 'WITHDRAWN')) st
     CROSS JOIN LATERAL fn_compute_term_standing(st.student_id, p_term_id) r
    ON CONFLICT (student_id, term_id) DO UPDATE
       SET credits_attempted  = EXCLUDED.credits_attempted,
           credits_earned     = EXCLUDED.credits_earned,
           gpa_credits        = EXCLUDED.gpa_credits,
           term_gpa           = EXCLUDED.term_gpa,
           cumulative_gpa     = EXCLUDED.cumulative_gpa,
           cumulative_credits = EXCLUDED.cumulative_credits,
           standing           = EXCLUDED.standing,
           computed_at        = EXCLUDED.computed_at;
    GET DIAGNOSTICS v_students = ROW_COUNT;

    UPDATE student st SET student_status = 'SUSPENDED'
      FROM term_standing ts
     WHERE ts.student_id = st.student_id AND ts.term_id = p_term_id
       AND ts.standing = 'SUSPENSION' AND st.student_status = 'ACTIVE';
    GET DIAGNOSTICS v_suspended = ROW_COUNT;

    UPDATE academic_term SET term_status = 'COMPLETED' WHERE term_id = p_term_id;
    PERFORM fn_refresh_reporting();

    RAISE NOTICE 'Term % closed: % standing records, % suspension(s), % incomplete(s)',
                 v_term.term_code, v_students, v_suspended, v_ungraded;
END;
$$;

-- -----------------------------------------------------------------------------
-- P6. Confer a degree after a successful degree audit
-- -----------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_award_degree(p_student_id integer, p_term_id smallint)
LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_student record;
    v_term    record;
    v_unmet   text;
    v_cgpa    numeric;
    v_credits numeric;
    v_honors  text;
BEGIN
    IF NOT fn_is_registrar() THEN
        RAISE EXCEPTION 'Only the registrar may award degrees' USING ERRCODE = 'UR050';
    END IF;

    SELECT st.student_status, st.program_id, p.degree_level
      INTO v_student
      FROM student st JOIN program p ON p.program_id = st.program_id
     WHERE st.student_id = p_student_id
       FOR UPDATE OF st;
    IF NOT FOUND OR v_student.student_status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Student % is not an active student', p_student_id USING ERRCODE = 'UR009';
    END IF;

    SELECT * INTO v_term FROM academic_term WHERE term_id = p_term_id;
    IF v_term.term_status IS DISTINCT FROM 'COMPLETED' THEN
        RAISE EXCEPTION 'Degrees are awarded only for completed terms' USING ERRCODE = 'UR040';
    END IF;

    SELECT string_agg(format('%s: %s of %s', requirement, achieved, required), '; ' ORDER BY requirement_no)
      INTO v_unmet
      FROM fn_degree_audit(p_student_id)
     WHERE NOT is_met;
    IF v_unmet IS NOT NULL THEN
        RAISE EXCEPTION 'Degree requirements not met for student %: %', p_student_id, v_unmet
              USING ERRCODE = 'UR040';
    END IF;

    v_cgpa    := fn_cumulative_gpa(p_student_id);
    v_credits := fn_credits_earned(p_student_id);
    v_honors  := CASE
        WHEN v_student.degree_level IN ('MSc', 'MBA', 'PhD') THEN
             CASE WHEN v_cgpa >= 3.75 THEN 'DISTINCTION' END
        WHEN v_cgpa >= 3.90 THEN 'SUMMA_CUM_LAUDE'
        WHEN v_cgpa >= 3.75 THEN 'MAGNA_CUM_LAUDE'
        WHEN v_cgpa >= 3.50 THEN 'CUM_LAUDE'
    END;

    INSERT INTO degree_award (student_id, program_id, term_id, award_date, final_cgpa, total_credits, honors)
    VALUES (p_student_id, v_student.program_id, p_term_id, v_term.end_date + 14, v_cgpa, v_credits, v_honors);

    UPDATE student SET student_status = 'GRADUATED' WHERE student_id = p_student_id;
END;
$$;
