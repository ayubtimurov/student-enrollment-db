-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 02 - Functions (business rules, GPA calculation, security helpers)
-- =============================================================================
--  Conventions
--    fn_*   functions         sp_*   procedures         tf_*   trigger functions
--  Custom SQLSTATE codes raised by this system (class "UR"):
--    UR001 section full              UR002 timetable clash         UR003 missing prerequisite
--    UR004 active hold               UR005 credit overload         UR006 course already passed
--    UR007 already registered        UR008 registration not open   UR009 student not active
--    UR010 prerequisite cycle        UR011 room too small          UR012 room/instructor clash
--    UR020 immutable column          UR021 section not open        UR022 two sections of a course
--    UR023 illegal status change     UR024 grade posting rule      UR025 closed-term grade change
--    UR030 assessment weights        UR031 score invalid           UR040 degree requirements
--    UR041 term closing              UR050 not authorised
-- =============================================================================

\set ON_ERROR_STOP on
SET search_path TO academic, public;

-- -----------------------------------------------------------------------------
-- Security helpers (who is calling?)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_current_person_id()
RETURNS integer
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    SELECT person_id FROM user_account WHERE db_username = current_user::text;
$$;
COMMENT ON FUNCTION fn_current_person_id() IS 'person_id of the database role currently executing (NULL if unmapped)';

CREATE OR REPLACE FUNCTION fn_is_registrar()
RETURNS boolean
LANGUAGE plpgsql STABLE
SET search_path = academic, pg_temp
AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND rolsuper) THEN
        RETURN true;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ur_registrar') THEN
        RETURN pg_has_role(current_user, 'ur_registrar', 'MEMBER');
    END IF;
    RETURN false;
END;
$$;
COMMENT ON FUNCTION fn_is_registrar() IS 'True for superusers and members of ur_registrar';

CREATE OR REPLACE FUNCTION fn_teaches_section(p_section_id integer)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    SELECT EXISTS (SELECT 1 FROM course_section
                   WHERE section_id = p_section_id
                     AND instructor_id = fn_current_person_id());
$$;

CREATE OR REPLACE FUNCTION fn_owns_enrollment(p_enrollment_id integer)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    -- evaluated under the caller's row-level security: a student only sees own rows
    SELECT EXISTS (SELECT 1 FROM enrollment
                   WHERE enrollment_id = p_enrollment_id
                     AND student_id = fn_current_person_id());
$$;

-- -----------------------------------------------------------------------------
-- GPA and credit calculations
--   Policy: grade replacement - when a course is repeated, only the most recent
--   attempt that carries quality points counts in the cumulative GPA.
--   Credits are earned once per course (first passing attempt is enough).
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_cumulative_gpa(p_student_id integer, p_as_of_term_id smallint DEFAULT NULL)
RETURNS numeric
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    WITH attempts AS (
        SELECT c.credits, g.grade_points,
               row_number() OVER (PARTITION BY s.course_id ORDER BY t.start_date DESC) AS rn
        FROM enrollment e
        JOIN course_section s ON s.section_id = e.section_id
        JOIN academic_term  t ON t.term_id    = s.term_id
        JOIN course         c ON c.course_id  = s.course_id
        JOIN grade_scale    g ON g.grade_code = e.grade_code
        WHERE e.student_id = p_student_id
          AND g.counts_in_gpa
          AND (p_as_of_term_id IS NULL
               OR t.start_date <= (SELECT start_date FROM academic_term WHERE term_id = p_as_of_term_id))
    )
    SELECT round(sum(grade_points * credits) / NULLIF(sum(credits), 0), 2)
    FROM attempts
    WHERE rn = 1;
$$;
COMMENT ON FUNCTION fn_cumulative_gpa(integer, smallint) IS 'Cumulative GPA with grade replacement, optionally as of the end of a term';

CREATE OR REPLACE FUNCTION fn_term_gpa(p_student_id integer, p_term_id smallint)
RETURNS numeric
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    SELECT round(sum(g.grade_points * c.credits) / NULLIF(sum(c.credits), 0), 2)
    FROM enrollment e
    JOIN course_section s ON s.section_id = e.section_id
    JOIN course         c ON c.course_id  = s.course_id
    JOIN grade_scale    g ON g.grade_code = e.grade_code
    WHERE e.student_id = p_student_id
      AND s.term_id    = p_term_id
      AND g.counts_in_gpa;
$$;

CREATE OR REPLACE FUNCTION fn_credits_earned(p_student_id integer, p_as_of_term_id smallint DEFAULT NULL)
RETURNS numeric
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    SELECT COALESCE(sum(credits), 0)
    FROM (
        SELECT DISTINCT ON (s.course_id) c.credits
        FROM enrollment e
        JOIN course_section s ON s.section_id = e.section_id
        JOIN academic_term  t ON t.term_id    = s.term_id
        JOIN course         c ON c.course_id  = s.course_id
        JOIN grade_scale    g ON g.grade_code = e.grade_code
        WHERE e.student_id = p_student_id
          AND g.earns_credit
          AND (p_as_of_term_id IS NULL
               OR t.start_date <= (SELECT start_date FROM academic_term WHERE term_id = p_as_of_term_id))
    ) passed;
$$;

CREATE OR REPLACE FUNCTION fn_term_credit_load(p_student_id integer, p_term_id smallint)
RETURNS numeric
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    SELECT COALESCE(sum(c.credits), 0)
    FROM enrollment e
    JOIN course_section s ON s.section_id = e.section_id
    JOIN course         c ON c.course_id  = s.course_id
    WHERE e.student_id = p_student_id
      AND s.term_id    = p_term_id
      AND e.enrollment_status IN ('ENROLLED', 'COMPLETED');
$$;

-- -----------------------------------------------------------------------------
-- Registration rules
-- -----------------------------------------------------------------------------

-- Returns NULL when every prerequisite is satisfied, otherwise the list of
-- missing ones. A prerequisite counts as satisfied when it was passed with at
-- least the minimum grade in an earlier term, or is being taken right now
-- (in-progress) in an earlier term.
CREATE OR REPLACE FUNCTION fn_missing_prerequisites(p_student_id integer, p_course_id integer, p_term_id smallint)
RETURNS text
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    SELECT string_agg(pc.course_code || ' (min ' || p.min_grade || ')', ', ' ORDER BY pc.course_code)
    FROM course_prerequisite p
    JOIN course      pc ON pc.course_id  = p.prereq_course_id
    JOIN grade_scale mg ON mg.grade_code = p.min_grade
    WHERE p.course_id = p_course_id
      AND NOT EXISTS (
            SELECT 1
            FROM enrollment e
            JOIN course_section s ON s.section_id = e.section_id
            JOIN academic_term  t ON t.term_id    = s.term_id
            LEFT JOIN grade_scale g ON g.grade_code = e.grade_code
            WHERE e.student_id = p_student_id
              AND s.course_id  = p.prereq_course_id
              AND t.start_date < (SELECT start_date FROM academic_term WHERE term_id = p_term_id)
              AND (   (e.enrollment_status = 'COMPLETED' AND g.is_passing
                       AND (g.grade_points IS NULL OR g.grade_points >= mg.grade_points))
                   OR  e.enrollment_status = 'ENROLLED'));
$$;

-- Returns NULL when the section does not overlap any section the student is
-- already enrolled in during the same term, otherwise the clashing sections.
CREATE OR REPLACE FUNCTION fn_schedule_conflict(p_student_id integer, p_section_id integer)
RETURNS text
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    SELECT string_agg(DISTINCT c.course_code || '-' || s2.section_number, ', ')
    FROM course_section  s1
    JOIN section_meeting m1 ON m1.section_id = s1.section_id
    JOIN course_section  s2 ON s2.term_id = s1.term_id AND s2.section_id <> s1.section_id
    JOIN enrollment      e  ON e.section_id = s2.section_id
                           AND e.student_id = p_student_id
                           AND e.enrollment_status = 'ENROLLED'
    JOIN section_meeting m2 ON m2.section_id = s2.section_id
    JOIN course          c  ON c.course_id  = s2.course_id
    WHERE s1.section_id    = p_section_id
      AND m1.day_of_week   = m2.day_of_week
      AND m1.start_time    < m2.end_time
      AND m2.start_time    < m1.end_time;
$$;

-- Single source of truth for registration eligibility. Used by the
-- registration procedure AND by the row-level security policy on ENROLLMENT,
-- so the rules hold no matter how a student tries to insert a row.
CREATE OR REPLACE FUNCTION fn_registration_error(
    p_student_id integer, p_section_id integer,
    OUT error_code text, OUT error_message text)
LANGUAGE plpgsql STABLE
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_student  record;
    v_sec      record;
    v_text     text;
    v_load     numeric;
BEGIN
    SELECT st.student_status, p.max_credits_per_term
      INTO v_student
      FROM student st JOIN program p ON p.program_id = st.program_id
     WHERE st.student_id = p_student_id;
    IF NOT FOUND THEN
        error_code := 'UR009'; error_message := format('Student %s does not exist', p_student_id); RETURN;
    END IF;
    IF v_student.student_status <> 'ACTIVE' THEN
        error_code := 'UR009';
        error_message := format('Student %s is not active (status %s)', p_student_id, v_student.student_status);
        RETURN;
    END IF;

    SELECT s.section_id, s.section_number, s.section_status, s.term_id, s.course_id,
           c.course_code, c.credits, t.term_code, t.term_status
      INTO v_sec
      FROM course_section s
      JOIN course c        ON c.course_id = s.course_id
      JOIN academic_term t ON t.term_id   = s.term_id
     WHERE s.section_id = p_section_id;
    IF NOT FOUND THEN
        error_code := 'UR021'; error_message := format('Section %s does not exist', p_section_id); RETURN;
    END IF;
    IF v_sec.term_status NOT IN ('REGISTRATION_OPEN', 'IN_PROGRESS') THEN
        error_code := 'UR008';
        error_message := format('Registration for term %s is not open (term status %s)', v_sec.term_code, v_sec.term_status);
        RETURN;
    END IF;
    IF v_sec.section_status <> 'OPEN' THEN
        error_code := 'UR021';
        error_message := format('Section %s-%s is %s', v_sec.course_code, v_sec.section_number, v_sec.section_status);
        RETURN;
    END IF;

    SELECT string_agg(hold_type, ', ') INTO v_text
      FROM student_hold WHERE student_id = p_student_id AND released_on IS NULL;
    IF v_text IS NOT NULL THEN
        error_code := 'UR004'; error_message := format('Student %s has an active hold: %s', p_student_id, v_text); RETURN;
    END IF;

    IF EXISTS (SELECT 1 FROM enrollment
               WHERE student_id = p_student_id AND section_id = p_section_id
                 AND enrollment_status <> 'DROPPED') THEN
        error_code := 'UR007';
        error_message := format('Student %s is already registered in %s-%s', p_student_id, v_sec.course_code, v_sec.section_number);
        RETURN;
    END IF;
    IF EXISTS (SELECT 1 FROM waitlist WHERE student_id = p_student_id AND section_id = p_section_id) THEN
        error_code := 'UR007';
        error_message := format('Student %s is already on the waiting list of %s-%s', p_student_id, v_sec.course_code, v_sec.section_number);
        RETURN;
    END IF;

    IF EXISTS (SELECT 1 FROM enrollment e JOIN course_section s ON s.section_id = e.section_id
               WHERE e.student_id = p_student_id AND s.course_id = v_sec.course_id
                 AND s.term_id = v_sec.term_id AND s.section_id <> p_section_id
                 AND e.enrollment_status <> 'DROPPED') THEN
        error_code := 'UR022';
        error_message := format('Student %s is already registered in another section of %s in %s',
                                p_student_id, v_sec.course_code, v_sec.term_code);
        RETURN;
    END IF;

    SELECT e.grade_code INTO v_text
      FROM enrollment e
      JOIN course_section s ON s.section_id = e.section_id
      JOIN grade_scale    g ON g.grade_code = e.grade_code
     WHERE e.student_id = p_student_id AND s.course_id = v_sec.course_id
       AND g.is_passing AND (g.grade_points IS NULL OR g.grade_points >= 2.0)
     LIMIT 1;
    IF v_text IS NOT NULL THEN
        error_code := 'UR006';
        error_message := format('%s already passed with grade %s (repeats are allowed only below C)', v_sec.course_code, v_text);
        RETURN;
    END IF;

    v_text := fn_missing_prerequisites(p_student_id, v_sec.course_id, v_sec.term_id);
    IF v_text IS NOT NULL THEN
        error_code := 'UR003'; error_message := format('Missing prerequisite(s) for %s: %s', v_sec.course_code, v_text); RETURN;
    END IF;

    v_text := fn_schedule_conflict(p_student_id, p_section_id);
    IF v_text IS NOT NULL THEN
        error_code := 'UR002';
        error_message := format('%s-%s clashes with %s', v_sec.course_code, v_sec.section_number, v_text);
        RETURN;
    END IF;

    v_load := fn_term_credit_load(p_student_id, v_sec.term_id);
    IF v_load + v_sec.credits > v_student.max_credits_per_term THEN
        error_code := 'UR005';
        error_message := format('Credit limit exceeded: %s + %s > %s', v_load, v_sec.credits, v_student.max_credits_per_term);
        RETURN;
    END IF;
END;
$$;
COMMENT ON FUNCTION fn_registration_error(integer, integer) IS
    'Returns the first rule a registration would break (code, message) or NULLs when the student is eligible';

-- -----------------------------------------------------------------------------
-- Cross-user helpers (SECURITY DEFINER: they must see rows the caller cannot)
-- -----------------------------------------------------------------------------

-- Locks the section row (serialising concurrent registrations for it) and
-- returns how many seats are taken.
CREATE OR REPLACE FUNCTION fn_lock_section_seats(p_section_id integer, p_exclude_enrollment integer,
    OUT capacity integer, OUT section_status text, OUT course_id integer, OUT term_id smallint, OUT seats_taken integer)
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = academic, pg_temp
AS $$
BEGIN
    SELECT s.capacity, s.section_status, s.course_id, s.term_id
      INTO capacity, section_status, course_id, term_id
      FROM course_section s
     WHERE s.section_id = p_section_id
       FOR UPDATE;
    SELECT count(*) INTO seats_taken
      FROM enrollment e
     WHERE e.section_id = p_section_id
       AND e.enrollment_status IN ('ENROLLED', 'COMPLETED')
       AND e.enrollment_id IS DISTINCT FROM p_exclude_enrollment;
END;
$$;

CREATE OR REPLACE FUNCTION fn_has_other_section(p_student_id integer, p_course_id integer,
                                                p_term_id smallint, p_section_id integer)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = academic, pg_temp
AS $$
    SELECT EXISTS (
        SELECT 1 FROM enrollment e JOIN course_section s ON s.section_id = e.section_id
        WHERE e.student_id = p_student_id AND s.course_id = p_course_id AND s.term_id = p_term_id
          AND e.section_id <> p_section_id
          AND e.enrollment_status IN ('ENROLLED', 'COMPLETED', 'WITHDRAWN'));
$$;

CREATE OR REPLACE FUNCTION fn_waitlist_position(p_student_id integer, p_section_id integer)
RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = academic, pg_temp
AS $$
    SELECT pos::integer FROM (
        SELECT student_id, row_number() OVER (ORDER BY requested_at, student_id) AS pos
        FROM waitlist WHERE section_id = p_section_id) q
    WHERE student_id = p_student_id;
$$;

-- Moves students from the head of the waiting list into free seats.
CREATE OR REPLACE FUNCTION fn_promote_waitlist(p_section_id integer)
RETURNS integer
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_cap     integer;
    v_status  text;
    v_taken   integer;
    v_next    integer;
    v_done    integer := 0;
BEGIN
    SELECT capacity, section_status INTO v_cap, v_status
      FROM course_section WHERE section_id = p_section_id FOR UPDATE;
    IF v_status IS DISTINCT FROM 'OPEN' THEN
        RETURN 0;
    END IF;
    LOOP
        SELECT count(*) INTO v_taken FROM enrollment
         WHERE section_id = p_section_id AND enrollment_status IN ('ENROLLED', 'COMPLETED');
        EXIT WHEN v_taken >= v_cap;

        SELECT w.student_id INTO v_next
          FROM waitlist w JOIN student st ON st.student_id = w.student_id
         WHERE w.section_id = p_section_id AND st.student_status = 'ACTIVE'
         ORDER BY w.requested_at, w.student_id
         LIMIT 1;
        EXIT WHEN NOT FOUND;

        BEGIN
            INSERT INTO enrollment (student_id, section_id)
            VALUES (v_next, p_section_id)
            ON CONFLICT (student_id, section_id) DO UPDATE
               SET enrollment_status = 'ENROLLED', enrolled_at = now()
             WHERE enrollment.enrollment_status = 'DROPPED';
            v_done := v_done + 1;
        EXCEPTION WHEN SQLSTATE 'UR022' OR SQLSTATE 'UR001' THEN
            NULL;   -- no longer eligible: just leave the queue
        END;
        DELETE FROM waitlist WHERE student_id = v_next AND section_id = p_section_id;
    END LOOP;
    RETURN v_done;
END;
$$;
COMMENT ON FUNCTION fn_promote_waitlist(integer) IS 'FIFO promotion from the waiting list while seats are free';

-- Append-only grade audit writer; refuses to run outside a trigger.
CREATE OR REPLACE FUNCTION fn_write_grade_audit(p_enrollment_id integer, p_old varchar, p_new varchar, p_actor text)
RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = academic, pg_temp
AS $$
BEGIN
    IF pg_trigger_depth() = 0 THEN
        RAISE EXCEPTION 'fn_write_grade_audit may only be called by a trigger' USING ERRCODE = 'UR050';
    END IF;
    INSERT INTO grade_audit (enrollment_id, old_grade, new_grade, changed_by, reason)
    VALUES (p_enrollment_id, p_old, p_new, p_actor,
            NULLIF(current_setting('app.grade_change_reason', true), ''));
END;
$$;

-- -----------------------------------------------------------------------------
-- Grading helpers
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_letter_grade(p_percent numeric)
RETURNS varchar
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    SELECT grade_code FROM grade_scale
    WHERE min_percent IS NOT NULL AND min_percent <= p_percent
    ORDER BY min_percent DESC
    LIMIT 1;
$$;

-- Weighted final percentage; an assessment without a score counts as 0.
CREATE OR REPLACE FUNCTION fn_final_percent(p_enrollment_id integer)
RETURNS numeric
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    SELECT round(100 * sum(COALESCE(sc.score, 0) / a.max_score * a.weight_percent)
                 / NULLIF(sum(a.weight_percent), 0), 2)
    FROM enrollment e
    JOIN assessment a ON a.section_id = e.section_id
    LEFT JOIN assessment_score sc ON sc.assessment_id = a.assessment_id
                                 AND sc.enrollment_id = e.enrollment_id
    WHERE e.enrollment_id = p_enrollment_id;
$$;

-- -----------------------------------------------------------------------------
-- Academic standing (official end-of-term record)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_compute_term_standing(p_student_id integer, p_term_id smallint)
RETURNS academic.term_standing
LANGUAGE plpgsql STABLE
SET search_path = academic, pg_temp
AS $$
DECLARE
    r        term_standing;
    v_prev   text;
    v_start  date;
BEGIN
    SELECT start_date INTO v_start FROM academic_term WHERE term_id = p_term_id;
    r.student_id := p_student_id;
    r.term_id    := p_term_id;

    SELECT COALESCE(sum(c.credits), 0),
           COALESCE(sum(c.credits) FILTER (WHERE g.earns_credit), 0),
           COALESCE(sum(c.credits) FILTER (WHERE g.counts_in_gpa), 0),
           round(sum(g.grade_points * c.credits) FILTER (WHERE g.counts_in_gpa)
                 / NULLIF(sum(c.credits) FILTER (WHERE g.counts_in_gpa), 0), 2)
      INTO r.credits_attempted, r.credits_earned, r.gpa_credits, r.term_gpa
      FROM enrollment e
      JOIN course_section s ON s.section_id = e.section_id
      JOIN course         c ON c.course_id  = s.course_id
      JOIN grade_scale    g ON g.grade_code = e.grade_code
     WHERE e.student_id = p_student_id
       AND s.term_id    = p_term_id
       AND e.enrollment_status IN ('COMPLETED', 'WITHDRAWN');

    r.cumulative_gpa     := fn_cumulative_gpa(p_student_id, p_term_id);
    r.cumulative_credits := fn_credits_earned(p_student_id, p_term_id);

    SELECT ts.standing INTO v_prev
      FROM term_standing ts JOIN academic_term t ON t.term_id = ts.term_id
     WHERE ts.student_id = p_student_id AND t.start_date < v_start
     ORDER BY t.start_date DESC
     LIMIT 1;

    r.standing := CASE
        WHEN r.cumulative_gpa IS NULL OR r.cumulative_gpa >= 2.00 THEN
             CASE WHEN r.term_gpa >= 3.50 AND r.gpa_credits >= 12 THEN 'DEANS_LIST' ELSE 'GOOD' END
        WHEN v_prev IN ('PROBATION', 'SUSPENSION') THEN 'SUSPENSION'
        WHEN v_prev = 'WARNING'                    THEN 'PROBATION'
        ELSE 'WARNING'
    END;
    r.computed_at := now();
    RETURN r;
END;
$$;
COMMENT ON FUNCTION fn_compute_term_standing(integer, smallint) IS
    'Dean''s list: term GPA >= 3.50 on >= 12 graded credits; below 2.00 cumulative: WARNING -> PROBATION -> SUSPENSION';

CREATE OR REPLACE FUNCTION fn_recompute_standing(p_student_id integer)
RETURNS integer
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_term  smallint;
    v_n     integer := 0;
BEGIN
    FOR v_term IN
        SELECT ts.term_id FROM term_standing ts JOIN academic_term t ON t.term_id = ts.term_id
        WHERE ts.student_id = p_student_id ORDER BY t.start_date
    LOOP
        DELETE FROM term_standing WHERE student_id = p_student_id AND term_id = v_term;
        INSERT INTO term_standing SELECT * FROM fn_compute_term_standing(p_student_id, v_term);
        v_n := v_n + 1;
    END LOOP;
    RETURN v_n;
END;
$$;

-- -----------------------------------------------------------------------------
-- Degree audit and curriculum queries
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_degree_audit(p_student_id integer)
RETURNS TABLE (requirement_no integer, requirement text, required numeric, achieved numeric, is_met boolean)
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    WITH prog AS (
        SELECT p.* FROM student st JOIN program p ON p.program_id = st.program_id
        WHERE st.student_id = p_student_id
    ),
    passed AS (                       -- each course counted once
        SELECT DISTINCT ON (s.course_id) s.course_id, c.credits, c.course_level
        FROM enrollment e
        JOIN course_section s ON s.section_id = e.section_id
        JOIN course         c ON c.course_id  = s.course_id
        JOIN grade_scale    g ON g.grade_code = e.grade_code
        WHERE e.student_id = p_student_id AND g.earns_credit
    ),
    core AS (
        SELECT pc.course_id FROM program_course pc JOIN prog ON prog.program_id = pc.program_id
        WHERE pc.requirement_type = 'CORE'
    ),
    cgpa AS (SELECT fn_cumulative_gpa(p_student_id) AS v)
    SELECT 1, 'Total credits earned', prog.total_credits_required,
           COALESCE((SELECT sum(credits) FROM passed), 0),
           COALESCE((SELECT sum(credits) FROM passed), 0) >= prog.total_credits_required
    FROM prog
    UNION ALL
    SELECT 2, 'Upper-level credits (level ' || prog.upper_level_from || '+)', prog.min_upper_level_credits,
           COALESCE((SELECT sum(credits) FROM passed WHERE course_level >= prog.upper_level_from), 0),
           COALESCE((SELECT sum(credits) FROM passed WHERE course_level >= prog.upper_level_from), 0)
               >= prog.min_upper_level_credits
    FROM prog
    UNION ALL
    SELECT 3, 'Core courses passed', (SELECT count(*) FROM core),
           (SELECT count(*) FROM core JOIN passed USING (course_id)),
           (SELECT count(*) FROM core) = (SELECT count(*) FROM core JOIN passed USING (course_id))
    FROM prog
    UNION ALL
    SELECT 4, 'Cumulative GPA', prog.min_cgpa, COALESCE(cgpa.v, 0), COALESCE(cgpa.v, 0) >= prog.min_cgpa
    FROM prog, cgpa
    ORDER BY 1;
$$;
COMMENT ON FUNCTION fn_degree_audit(integer) IS 'Checks every graduation requirement of the student''s programme';

-- All direct and indirect prerequisites of a course (recursive query with cycle guard).
CREATE OR REPLACE FUNCTION fn_prerequisite_chain(p_course_code varchar)
RETURNS TABLE (depth integer, prerequisite varchar, title varchar, required_for varchar, min_grade varchar, path text)
LANGUAGE sql STABLE
SET search_path = academic, pg_temp
AS $$
    WITH RECURSIVE chain AS (
        SELECT 1 AS depth, p.course_id, p.prereq_course_id, p.min_grade,
               ARRAY[p.course_id, p.prereq_course_id] AS trail
        FROM course_prerequisite p
        JOIN course c ON c.course_id = p.course_id
        WHERE c.course_code = p_course_code
      UNION ALL
        SELECT ch.depth + 1, p.course_id, p.prereq_course_id, p.min_grade,
               ch.trail || p.prereq_course_id
        FROM chain ch
        JOIN course_prerequisite p ON p.course_id = ch.prereq_course_id
        WHERE p.prereq_course_id <> ALL (ch.trail)          -- cycle guard
    )
    SELECT ch.depth, pc.course_code, pc.title, rc.course_code, ch.min_grade,
           (SELECT string_agg(c2.course_code, ' <- ' ORDER BY x.ord)
              FROM unnest(ch.trail) WITH ORDINALITY AS x(cid, ord)
              JOIN course c2 ON c2.course_id = x.cid)
    FROM chain ch
    JOIN course pc ON pc.course_id = ch.prereq_course_id
    JOIN course rc ON rc.course_id = ch.course_id
    ORDER BY ch.depth, pc.course_code;
$$;
