-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 03 - Triggers (integrity rules that CHECK constraints cannot express)
-- =============================================================================

\set ON_ERROR_STOP on
SET search_path TO academic, public;

-- -----------------------------------------------------------------------------
-- T1. Keep person.updated_at current
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_set_updated_at()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_person_updated_at
    BEFORE UPDATE ON person
    FOR EACH ROW EXECUTE FUNCTION tf_set_updated_at();

-- -----------------------------------------------------------------------------
-- T2. The prerequisite graph must stay acyclic (A needs B needs ... needs A)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_prerequisite_no_cycle()
RETURNS trigger LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
BEGIN
    IF NEW.course_id = NEW.prereq_course_id THEN
        RETURN NEW;                               -- self-reference: left to CHECK ck_prereq_not_self
    END IF;
    IF EXISTS (
        WITH RECURSIVE reach(course_id) AS (
            SELECT NEW.prereq_course_id
          UNION                                   -- UNION (not ALL) terminates on cycles
            SELECT p.prereq_course_id
            FROM course_prerequisite p JOIN reach r ON p.course_id = r.course_id
        )
        SELECT 1 FROM reach WHERE course_id = NEW.course_id)
    THEN
        RAISE EXCEPTION 'Prerequisite cycle: course % is (indirectly) a prerequisite of course %',
                        NEW.course_id, NEW.prereq_course_id
              USING ERRCODE = 'UR010';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_prerequisite_no_cycle
    BEFORE INSERT OR UPDATE ON course_prerequisite
    FOR EACH ROW EXECUTE FUNCTION tf_prerequisite_no_cycle();

-- -----------------------------------------------------------------------------
-- T3. Section capacity may not exceed the room capacity
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_section_room_capacity()
RETURNS trigger LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_room_cap integer;
BEGIN
    IF NEW.room_id IS NOT NULL THEN
        SELECT capacity INTO v_room_cap FROM classroom WHERE room_id = NEW.room_id;
        IF NEW.capacity > v_room_cap THEN
            RAISE EXCEPTION 'Section capacity % exceeds room capacity %', NEW.capacity, v_room_cap
                  USING ERRCODE = 'UR011';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_section_room_capacity
    BEFORE INSERT OR UPDATE OF capacity, room_id ON course_section
    FOR EACH ROW EXECUTE FUNCTION tf_section_room_capacity();

-- -----------------------------------------------------------------------------
-- T4. No double booking: a room or an instructor cannot be in two places at once
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_check_section_clashes(p_section_id integer)
RETURNS void LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v record;
BEGIN
    SELECT CASE WHEN s1.room_id = s2.room_id THEN 'Room' ELSE 'Instructor' END AS what,
           c2.course_code || '-' || s2.section_number AS other,
           m1.day_of_week, m1.start_time
      INTO v
      FROM course_section  s1
      JOIN section_meeting m1 ON m1.section_id = s1.section_id
      JOIN course_section  s2 ON s2.term_id = s1.term_id
                             AND s2.section_id <> s1.section_id
                             AND s2.section_status <> 'CANCELLED'
      JOIN section_meeting m2 ON m2.section_id = s2.section_id
                             AND m2.day_of_week = m1.day_of_week
                             AND m1.start_time < m2.end_time
                             AND m2.start_time < m1.end_time
      JOIN course c2 ON c2.course_id = s2.course_id
     WHERE s1.section_id = p_section_id
       AND s1.section_status <> 'CANCELLED'
       AND (s1.room_id = s2.room_id OR s1.instructor_id = s2.instructor_id)
     LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION '% double-booked: clashes with % on day % at %', v.what, v.other, v.day_of_week, v.start_time
              USING ERRCODE = 'UR012';
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION tf_meeting_clash()
RETURNS trigger LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
BEGIN
    PERFORM fn_check_section_clashes(NEW.section_id);
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_meeting_clash
    AFTER INSERT OR UPDATE ON section_meeting
    FOR EACH ROW EXECUTE FUNCTION tf_meeting_clash();

-- -----------------------------------------------------------------------------
-- T5. Section changes: re-check clashes, promote waiting list when capacity
--     grows, release everybody when a section is cancelled
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_section_after_update()
RETURNS trigger LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
BEGIN
    IF NEW.section_status = 'CANCELLED' AND OLD.section_status <> 'CANCELLED' THEN
        DELETE FROM waitlist WHERE section_id = NEW.section_id;
        UPDATE enrollment SET enrollment_status = 'DROPPED'
         WHERE section_id = NEW.section_id AND enrollment_status = 'ENROLLED';
        RETURN NULL;
    END IF;

    IF (NEW.room_id, NEW.instructor_id, NEW.term_id) IS DISTINCT FROM (OLD.room_id, OLD.instructor_id, OLD.term_id)
       OR (OLD.section_status = 'CANCELLED' AND NEW.section_status <> 'CANCELLED') THEN
        PERFORM fn_check_section_clashes(NEW.section_id);
    END IF;

    IF NEW.capacity > OLD.capacity OR (NEW.section_status = 'OPEN' AND OLD.section_status <> 'OPEN') THEN
        PERFORM fn_promote_waitlist(NEW.section_id);
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_section_after_update
    AFTER UPDATE ON course_section
    FOR EACH ROW EXECUTE FUNCTION tf_section_after_update();

-- -----------------------------------------------------------------------------
-- T6. Enrollment state machine, capacity and "one section per course per term"
--
--      ENROLLED --drop-->      DROPPED --re-register--> ENROLLED
--      ENROLLED --withdraw-->  WITHDRAWN (grade W)
--      ENROLLED --grade-->     COMPLETED (grade changes stay COMPLETED)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_enrollment_before()
RETURNS trigger LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_term   record;
    v_seats  record;
BEGIN
    SELECT t.term_status, t.term_code, t.add_drop_deadline, t.withdrawal_deadline
      INTO v_term
      FROM course_section s JOIN academic_term t ON t.term_id = s.term_id
     WHERE s.section_id = NEW.section_id;

    IF TG_OP = 'UPDATE' THEN
        IF NEW.student_id <> OLD.student_id OR NEW.section_id <> OLD.section_id THEN
            RAISE EXCEPTION 'The student or section of an enrollment cannot be changed (drop and re-register instead)'
                  USING ERRCODE = 'UR020';
        END IF;

        IF NEW.grade_code IS DISTINCT FROM OLD.grade_code THEN
            -- grade-driven transition
            IF OLD.enrollment_status = 'DROPPED' THEN
                RAISE EXCEPTION 'A dropped registration cannot receive a grade' USING ERRCODE = 'UR024';
            END IF;
            IF NEW.grade_code IS NOT NULL AND NEW.grade_code <> 'W'
               AND v_term.term_status NOT IN ('IN_PROGRESS', 'GRADING', 'COMPLETED') THEN
                RAISE EXCEPTION 'Grades for % cannot be posted before the term starts', v_term.term_code
                      USING ERRCODE = 'UR024';
            END IF;
            IF v_term.term_status = 'COMPLETED'
               AND COALESCE(current_setting('app.grade_change_reason', true), '') = '' THEN
                RAISE EXCEPTION 'Term % is closed: a grade change needs a reason (SET app.grade_change_reason = ''...'')',
                                v_term.term_code
                      USING ERRCODE = 'UR025';
            END IF;
            IF NEW.grade_code IS NULL THEN
                NEW.enrollment_status := 'ENROLLED';
                NEW.grade_posted_at   := NULL;
            ELSE
                NEW.enrollment_status := CASE WHEN NEW.grade_code = 'W' THEN 'WITHDRAWN' ELSE 'COMPLETED' END;
                NEW.grade_posted_at   := now();
            END IF;

        ELSIF NEW.enrollment_status IS DISTINCT FROM OLD.enrollment_status THEN
            -- status-driven transition
            CASE NEW.enrollment_status
                WHEN 'DROPPED' THEN
                    IF OLD.enrollment_status <> 'ENROLLED' THEN
                        RAISE EXCEPTION 'Only an ENROLLED registration can be dropped (was %)', OLD.enrollment_status
                              USING ERRCODE = 'UR023';
                    END IF;
                    IF NOT fn_is_registrar()
                       AND v_term.term_status NOT IN ('PLANNED', 'REGISTRATION_OPEN')
                       AND current_date > v_term.add_drop_deadline THEN
                        RAISE EXCEPTION 'The add/drop deadline (%) has passed: withdraw instead', v_term.add_drop_deadline
                              USING ERRCODE = 'UR023';
                    END IF;
                WHEN 'WITHDRAWN' THEN
                    IF OLD.enrollment_status <> 'ENROLLED' THEN
                        RAISE EXCEPTION 'Only an ENROLLED registration can be withdrawn (was %)', OLD.enrollment_status
                              USING ERRCODE = 'UR023';
                    END IF;
                    IF NOT fn_is_registrar()
                       AND NOT (v_term.term_status = 'IN_PROGRESS' AND current_date <= v_term.withdrawal_deadline) THEN
                        RAISE EXCEPTION 'Withdrawal is not possible now (deadline %)', v_term.withdrawal_deadline
                              USING ERRCODE = 'UR023';
                    END IF;
                    NEW.grade_code      := 'W';
                    NEW.grade_posted_at := now();
                WHEN 'ENROLLED' THEN
                    IF OLD.enrollment_status <> 'DROPPED' THEN
                        RAISE EXCEPTION 'Illegal status change % -> ENROLLED', OLD.enrollment_status
                              USING ERRCODE = 'UR023';
                    END IF;
                WHEN 'COMPLETED' THEN
                    RAISE EXCEPTION 'An enrollment becomes COMPLETED only when a grade is posted'
                          USING ERRCODE = 'UR023';
            END CASE;
        END IF;

        IF NEW.enrollment_status IS DISTINCT FROM OLD.enrollment_status THEN
            NEW.status_changed_at := now();
        END IF;
    END IF;

    -- Entering a seat-occupying state: check the section, then capacity.
    IF NEW.enrollment_status IN ('ENROLLED', 'COMPLETED')
       AND (TG_OP = 'INSERT' OR OLD.enrollment_status NOT IN ('ENROLLED', 'COMPLETED')) THEN

        SELECT * INTO v_seats FROM fn_lock_section_seats(NEW.section_id, NEW.enrollment_id);

        IF v_seats.section_status = 'CANCELLED' THEN
            RAISE EXCEPTION 'Section % is cancelled', NEW.section_id USING ERRCODE = 'UR021';
        END IF;
        IF fn_has_other_section(NEW.student_id, v_seats.course_id, v_seats.term_id, NEW.section_id) THEN
            RAISE EXCEPTION 'Student % already takes another section of this course in %', NEW.student_id, v_term.term_code
                  USING ERRCODE = 'UR022';
        END IF;
        IF COALESCE(current_setting('app.override_capacity', true), 'off') <> 'on'
           AND v_seats.seats_taken >= v_seats.capacity THEN
            RAISE EXCEPTION 'Section % is full (% of % seats taken)', NEW.section_id, v_seats.seats_taken, v_seats.capacity
                  USING ERRCODE = 'UR001';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_enrollment_before
    BEFORE INSERT OR UPDATE ON enrollment
    FOR EACH ROW EXECUTE FUNCTION tf_enrollment_before();

-- -----------------------------------------------------------------------------
-- T7. After an enrollment changes: clean the waiting list, promote the next
--     student into a freed seat, audit grades, refresh closed-term standing
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_enrollment_after()
RETURNS trigger LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
BEGIN
    IF NEW.enrollment_status = 'ENROLLED'
       AND (TG_OP = 'INSERT' OR OLD.enrollment_status <> 'ENROLLED') THEN
        DELETE FROM waitlist WHERE student_id = NEW.student_id AND section_id = NEW.section_id;
    END IF;

    IF TG_OP = 'UPDATE' THEN
        IF OLD.enrollment_status = 'ENROLLED' AND NEW.enrollment_status IN ('DROPPED', 'WITHDRAWN') THEN
            PERFORM fn_promote_waitlist(NEW.section_id);
        END IF;

        IF NEW.grade_code IS DISTINCT FROM OLD.grade_code THEN
            PERFORM fn_write_grade_audit(NEW.enrollment_id, OLD.grade_code, NEW.grade_code, current_user::text);

            IF EXISTS (SELECT 1 FROM course_section s JOIN academic_term t ON t.term_id = s.term_id
                       WHERE s.section_id = NEW.section_id AND t.term_status = 'COMPLETED') THEN
                PERFORM fn_recompute_standing(NEW.student_id);
            END IF;
        END IF;
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_enrollment_after
    AFTER INSERT OR UPDATE ON enrollment
    FOR EACH ROW EXECUTE FUNCTION tf_enrollment_after();

-- -----------------------------------------------------------------------------
-- T8. Waiting list: only for sections the student is not already enrolled in
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_waitlist_before_insert()
RETURNS trigger LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM enrollment
               WHERE student_id = NEW.student_id AND section_id = NEW.section_id
                 AND enrollment_status IN ('ENROLLED', 'COMPLETED')) THEN
        RAISE EXCEPTION 'Student % is already enrolled in section %', NEW.student_id, NEW.section_id
              USING ERRCODE = 'UR007';
    END IF;
    IF (SELECT section_status FROM course_section WHERE section_id = NEW.section_id) = 'CANCELLED' THEN
        RAISE EXCEPTION 'Section % is cancelled', NEW.section_id USING ERRCODE = 'UR021';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_waitlist_before_insert
    BEFORE INSERT ON waitlist
    FOR EACH ROW EXECUTE FUNCTION tf_waitlist_before_insert();

-- -----------------------------------------------------------------------------
-- T9. Assessment weights of a section may not add up to more than 100 %
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_assessment_weights()
RETURNS trigger LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_other numeric;
BEGIN
    SELECT COALESCE(sum(weight_percent), 0) INTO v_other
      FROM assessment
     WHERE section_id = NEW.section_id AND assessment_id <> NEW.assessment_id;
    IF v_other + NEW.weight_percent > 100 THEN
        RAISE EXCEPTION 'Assessment weights of section % would total % %%', NEW.section_id, v_other + NEW.weight_percent
              USING ERRCODE = 'UR030';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_assessment_weights
    BEFORE INSERT OR UPDATE OF weight_percent, section_id ON assessment
    FOR EACH ROW EXECUTE FUNCTION tf_assessment_weights();

-- -----------------------------------------------------------------------------
-- T10. A score must belong to the same section and stay within max_score
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tf_assessment_score_valid()
RETURNS trigger LANGUAGE plpgsql
SET search_path = academic, pg_temp
AS $$
DECLARE
    v_a record;
    v_e record;
BEGIN
    SELECT section_id, max_score INTO v_a FROM assessment WHERE assessment_id = NEW.assessment_id;
    SELECT section_id, enrollment_status INTO v_e FROM enrollment WHERE enrollment_id = NEW.enrollment_id;
    IF v_a.section_id <> v_e.section_id THEN
        RAISE EXCEPTION 'Enrollment % does not belong to the section of assessment %', NEW.enrollment_id, NEW.assessment_id
              USING ERRCODE = 'UR031';
    END IF;
    IF v_e.enrollment_status NOT IN ('ENROLLED', 'COMPLETED') THEN
        RAISE EXCEPTION 'Enrollment % is %, scores cannot be recorded', NEW.enrollment_id, v_e.enrollment_status
              USING ERRCODE = 'UR031';
    END IF;
    IF NEW.score > v_a.max_score THEN
        RAISE EXCEPTION 'Score % exceeds the maximum of %', NEW.score, v_a.max_score USING ERRCODE = 'UR031';
    END IF;
    IF TG_OP = 'UPDATE' AND NEW.score IS DISTINCT FROM OLD.score THEN
        NEW.graded_at := now();
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_assessment_score_valid
    BEFORE INSERT OR UPDATE ON assessment_score
    FOR EACH ROW EXECUTE FUNCTION tf_assessment_score_valid();
