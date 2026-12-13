-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 05 - Views and materialized views
--
--  Views marked security_invoker = true are evaluated with the privileges and
--  row-level-security policies of the CALLER (a student sees only own rows).
--  The aggregate views without that option run with the owner's rights: they
--  expose statistics only, never personal rows, so analysts can use them
--  without access to the base tables (views as a security mechanism).
-- =============================================================================

\set ON_ERROR_STOP on
SET search_path TO academic, public;

-- -----------------------------------------------------------------------------
-- V1. Every finished attempt of a course, with GPA-replacement flag
-- -----------------------------------------------------------------------------
CREATE VIEW v_course_attempt WITH (security_invoker = true) AS
SELECT e.enrollment_id,
       e.student_id,
       s.section_id,
       s.course_id,
       s.term_id,
       t.term_code,
       t.start_date                              AS term_start,
       c.course_code,
       c.title,
       c.credits,
       c.course_level,
       e.grading_basis,
       e.enrollment_status,
       e.grade_code,
       g.grade_points,
       g.is_passing,
       g.earns_credit,
       g.counts_in_gpa,
       -- latest GPA-bearing attempt of a course replaces the earlier ones
       COALESCE(g.counts_in_gpa
                AND row_number() OVER (PARTITION BY e.student_id, s.course_id, g.counts_in_gpa
                                       ORDER BY t.start_date DESC) = 1, false) AS counts_in_cgpa
FROM enrollment e
JOIN course_section s ON s.section_id = e.section_id
JOIN academic_term  t ON t.term_id    = s.term_id
JOIN course         c ON c.course_id  = s.course_id
JOIN grade_scale    g ON g.grade_code = e.grade_code
WHERE e.enrollment_status IN ('COMPLETED', 'WITHDRAWN');

-- -----------------------------------------------------------------------------
-- V2. Official transcript lines
-- -----------------------------------------------------------------------------
CREATE VIEW v_transcript WITH (security_invoker = true) AS
SELECT a.student_id,
       st.student_number,
       p.first_name || ' ' || p.last_name           AS student_name,
       a.term_code,
       a.term_start,
       a.course_code,
       a.title,
       a.credits,
       a.grade_code,
       a.grade_points,
       CASE WHEN a.counts_in_cgpa THEN a.grade_points * a.credits END AS quality_points,
       CASE WHEN a.counts_in_gpa AND NOT a.counts_in_cgpa THEN 'Repeated - excluded from GPA'
            WHEN a.grade_code = 'W' THEN 'Withdrawn'
            WHEN a.grade_code = 'I' THEN 'Incomplete'
            WHEN a.grading_basis = 'PASS_FAIL' THEN 'Pass/Fail'
       END                                           AS remark
FROM v_course_attempt a
JOIN student st ON st.student_id = a.student_id
JOIN person  p  ON p.person_id   = a.student_id;

-- -----------------------------------------------------------------------------
-- V3. Credits and cumulative GPA of every student (set-based; must agree with
--     fn_cumulative_gpa / fn_credits_earned - verified by the test suite)
-- -----------------------------------------------------------------------------
CREATE VIEW v_student_gpa WITH (security_invoker = true) AS
WITH attempts AS (
    SELECT * FROM v_course_attempt
),
earned AS (
    SELECT student_id, sum(credits) AS credits_earned
    FROM (SELECT DISTINCT student_id, course_id, credits FROM attempts WHERE earns_credit) x
    GROUP BY student_id
),
gpa AS (
    SELECT student_id,
           sum(credits)                                     AS credits_attempted,
           sum(credits) FILTER (WHERE counts_in_cgpa)       AS gpa_credits,
           round(sum(grade_points * credits) FILTER (WHERE counts_in_cgpa)
                 / NULLIF(sum(credits) FILTER (WHERE counts_in_cgpa), 0), 2) AS cumulative_gpa
    FROM attempts
    GROUP BY student_id
)
SELECT st.student_id,
       COALESCE(gpa.credits_attempted, 0) AS credits_attempted,
       COALESCE(earned.credits_earned, 0) AS credits_earned,
       COALESCE(gpa.gpa_credits, 0)       AS gpa_credits,
       gpa.cumulative_gpa
FROM student st
LEFT JOIN gpa    ON gpa.student_id    = st.student_id
LEFT JOIN earned ON earned.student_id = st.student_id;

-- -----------------------------------------------------------------------------
-- V4. Student profile (one row per student)
-- -----------------------------------------------------------------------------
CREATE VIEW v_student_profile WITH (security_invoker = true) AS
SELECT st.student_id,
       st.student_number,
       p.first_name,
       p.last_name,
       p.email,
       pr.program_code,
       pr.program_name,
       pr.degree_level,
       d.dept_name,
       t.term_code                                   AS admitted,
       ap.first_name || ' ' || ap.last_name          AS advisor,
       st.student_status,
       g.credits_earned,
       g.cumulative_gpa,
       (SELECT ts.standing FROM term_standing ts JOIN academic_term tt ON tt.term_id = ts.term_id
         WHERE ts.student_id = st.student_id ORDER BY tt.start_date DESC LIMIT 1) AS latest_standing,
       (SELECT count(*) FROM student_hold h
         WHERE h.student_id = st.student_id AND h.released_on IS NULL)           AS active_holds
FROM student st
JOIN person        p  ON p.person_id   = st.student_id
JOIN program       pr ON pr.program_id = st.program_id
JOIN department    d  ON d.dept_id     = pr.dept_id
JOIN academic_term t  ON t.term_id     = st.admit_term_id
LEFT JOIN person   ap ON ap.person_id  = st.advisor_id
LEFT JOIN v_student_gpa g ON g.student_id = st.student_id;

-- -----------------------------------------------------------------------------
-- V5. Section overview with live seat counts (aggregate, owner rights)
-- -----------------------------------------------------------------------------
CREATE VIEW v_section_overview AS
SELECT s.section_id,
       t.term_code,
       t.term_status,
       c.course_code,
       s.section_number,
       c.title,
       c.credits,
       ip.first_name || ' ' || ip.last_name AS instructor,
       r.building || ' ' || r.room_number    AS room,
       (SELECT string_agg(days || ' ' || to_char(start_time, 'HH24:MI') || '-' || to_char(end_time, 'HH24:MI'),
                          '; ' ORDER BY start_time)
          FROM (SELECT start_time, end_time,
                       string_agg(substr('MTWRFSU', day_of_week, 1), '' ORDER BY day_of_week) AS days
                  FROM section_meeting m WHERE m.section_id = s.section_id
                 GROUP BY start_time, end_time) g)                           AS schedule,
       s.capacity,
       COALESCE(en.enrolled, 0)                                             AS enrolled,
       COALESCE(wl.waitlisted, 0)                                           AS waitlisted,
       s.capacity - COALESCE(en.enrolled, 0)                                AS seats_available,
       s.delivery_mode,
       s.section_status
FROM course_section s
JOIN course        c ON c.course_id = s.course_id
JOIN academic_term t ON t.term_id   = s.term_id
LEFT JOIN person   ip ON ip.person_id = s.instructor_id
LEFT JOIN classroom r ON r.room_id    = s.room_id
LEFT JOIN (SELECT section_id, count(*) AS enrolled FROM enrollment
           WHERE enrollment_status IN ('ENROLLED', 'COMPLETED') GROUP BY section_id) en
       ON en.section_id = s.section_id
LEFT JOIN (SELECT section_id, count(*) AS waitlisted FROM waitlist GROUP BY section_id) wl
       ON wl.section_id = s.section_id;

-- -----------------------------------------------------------------------------
-- V6. Waiting-list positions (derived, FIFO)
-- -----------------------------------------------------------------------------
CREATE VIEW v_waitlist_position WITH (security_invoker = true) AS
SELECT w.section_id,
       t.term_code,
       c.course_code,
       s.section_number,
       w.student_id,
       st.student_number,
       w.requested_at,
       row_number() OVER (PARTITION BY w.section_id ORDER BY w.requested_at, w.student_id) AS position
FROM waitlist w
JOIN course_section s ON s.section_id = w.section_id
JOIN course         c ON c.course_id  = s.course_id
JOIN academic_term  t ON t.term_id    = s.term_id
JOIN student       st ON st.student_id = w.student_id;

-- -----------------------------------------------------------------------------
-- V7. Weekly timetable of students for open / running terms
-- -----------------------------------------------------------------------------
CREATE VIEW v_student_schedule WITH (security_invoker = true) AS
SELECT e.student_id,
       t.term_code,
       c.course_code,
       s.section_number,
       c.title,
       m.day_of_week,
       to_char(DATE '2024-01-01' + (m.day_of_week - 1), 'Dy') AS day_name,
       m.start_time,
       m.end_time,
       m.meeting_type,
       r.building || ' ' || r.room_number AS room,
       ip.last_name                       AS instructor
FROM enrollment e
JOIN course_section  s ON s.section_id = e.section_id
JOIN academic_term   t ON t.term_id    = s.term_id
JOIN course          c ON c.course_id  = s.course_id
JOIN section_meeting m ON m.section_id = s.section_id
LEFT JOIN classroom  r ON r.room_id    = s.room_id
LEFT JOIN person    ip ON ip.person_id = s.instructor_id
WHERE e.enrollment_status = 'ENROLLED'
  AND t.term_status IN ('REGISTRATION_OPEN', 'IN_PROGRESS');

-- -----------------------------------------------------------------------------
-- V8. Core courses an active student still has to pass
-- -----------------------------------------------------------------------------
CREATE VIEW v_unmet_core_courses WITH (security_invoker = true) AS
SELECT st.student_id,
       st.student_number,
       pr.program_code,
       c.course_code,
       c.title,
       pc.recommended_term,
       EXISTS (SELECT 1 FROM enrollment e JOIN course_section s ON s.section_id = e.section_id
               WHERE e.student_id = st.student_id AND s.course_id = c.course_id
                 AND e.enrollment_status = 'ENROLLED') AS in_progress
FROM student st
JOIN program        pr ON pr.program_id = st.program_id
JOIN program_course pc ON pc.program_id = st.program_id AND pc.requirement_type = 'CORE'
JOIN course          c ON c.course_id   = pc.course_id
WHERE st.student_status = 'ACTIVE'
  AND NOT EXISTS (SELECT 1 FROM v_course_attempt a
                  WHERE a.student_id = st.student_id AND a.course_id = c.course_id AND a.earns_credit);

-- -----------------------------------------------------------------------------
-- V9. Path to graduation (one row per student, all requirements side by side)
-- -----------------------------------------------------------------------------
CREATE VIEW v_path_to_graduation WITH (security_invoker = true) AS
WITH passed AS (                      -- each passed course once
    SELECT DISTINCT student_id, course_id, credits, course_level
    FROM v_course_attempt WHERE earns_credit
),
core_required AS (
    SELECT program_id, count(*) AS core_total
    FROM program_course WHERE requirement_type = 'CORE'
    GROUP BY program_id
),
progress AS (
    SELECT st.student_id,
           COALESCE(sum(ps.credits), 0)                                                       AS credits_earned,
           COALESCE(sum(ps.credits) FILTER (WHERE ps.course_level >= pr.upper_level_from), 0) AS upper_level_credits,
           count(pc.course_id)                                                                AS core_passed
    FROM student st
    JOIN program pr ON pr.program_id = st.program_id
    LEFT JOIN passed ps ON ps.student_id = st.student_id
    LEFT JOIN program_course pc ON pc.program_id = st.program_id
                               AND pc.course_id  = ps.course_id
                               AND pc.requirement_type = 'CORE'
    GROUP BY st.student_id
)
SELECT st.student_id,
       st.student_number,
       pr.program_code,
       st.student_status,
       pg.credits_earned,
       pr.total_credits_required          AS credits_required,
       pg.upper_level_credits,
       pr.min_upper_level_credits         AS upper_level_required,
       COALESCE(cr.core_total, 0)         AS core_total,
       pg.core_passed,
       g.cumulative_gpa,
       pr.min_cgpa,
       (    pg.credits_earned      >= pr.total_credits_required
        AND pg.upper_level_credits >= pr.min_upper_level_credits
        AND pg.core_passed         =  COALESCE(cr.core_total, 0)
        AND COALESCE(g.cumulative_gpa, 0) >= pr.min_cgpa) AS qualified
FROM student st
JOIN program  pr ON pr.program_id = st.program_id
JOIN progress pg ON pg.student_id = st.student_id
LEFT JOIN core_required cr ON cr.program_id = st.program_id
LEFT JOIN v_student_gpa g  ON g.student_id  = st.student_id;

-- -----------------------------------------------------------------------------
-- V10. Progress in running courses (weighted average of graded assessments)
-- -----------------------------------------------------------------------------
CREATE VIEW v_current_course_progress WITH (security_invoker = true) AS
SELECT e.enrollment_id,
       e.student_id,
       t.term_code,
       c.course_code,
       count(sc.score)                                          AS assessments_graded,
       count(a.assessment_id)                                   AS assessments_total,
       COALESCE(sum(a.weight_percent) FILTER (WHERE sc.score IS NOT NULL), 0) AS weight_graded,
       round(100 * sum(sc.score / a.max_score * a.weight_percent)
                 / NULLIF(sum(a.weight_percent) FILTER (WHERE sc.score IS NOT NULL), 0), 1) AS percent_so_far,
       fn_letter_grade(round(100 * sum(sc.score / a.max_score * a.weight_percent)
                 / NULLIF(sum(a.weight_percent) FILTER (WHERE sc.score IS NOT NULL), 0), 1)) AS letter_so_far
FROM enrollment e
JOIN course_section s ON s.section_id = e.section_id
JOIN academic_term  t ON t.term_id    = s.term_id
JOIN course         c ON c.course_id  = s.course_id
LEFT JOIN assessment a        ON a.section_id = s.section_id
LEFT JOIN assessment_score sc ON sc.assessment_id = a.assessment_id AND sc.enrollment_id = e.enrollment_id
WHERE e.enrollment_status = 'ENROLLED' AND t.term_status = 'IN_PROGRESS'
GROUP BY e.enrollment_id, e.student_id, t.term_code, c.course_code;

-- -----------------------------------------------------------------------------
-- V11. Instructor workload per term (aggregate, owner rights)
-- -----------------------------------------------------------------------------
CREATE VIEW v_instructor_workload AS
SELECT i.instructor_id,
       p.first_name || ' ' || p.last_name AS instructor,
       d.dept_code,
       i.academic_rank,
       t.term_code,
       count(DISTINCT s.section_id)                                           AS sections,
       count(e.enrollment_id)                                                 AS students,
       COALESCE(sum(c.credits) FILTER (WHERE e.enrollment_id IS NOT NULL), 0) AS student_credit_hours
FROM instructor i
JOIN person        p ON p.person_id = i.instructor_id
JOIN department    d ON d.dept_id   = i.dept_id
JOIN course_section s ON s.instructor_id = i.instructor_id AND s.section_status <> 'CANCELLED'
JOIN academic_term t ON t.term_id   = s.term_id
JOIN course        c ON c.course_id = s.course_id
LEFT JOIN enrollment e ON e.section_id = s.section_id
                      AND e.enrollment_status IN ('ENROLLED', 'COMPLETED', 'WITHDRAWN')
GROUP BY i.instructor_id, p.first_name, p.last_name, d.dept_code, i.academic_rank, t.term_code, t.start_date;

-- -----------------------------------------------------------------------------
-- V12. Course statistics over all terms (aggregate, owner rights)
-- -----------------------------------------------------------------------------
CREATE VIEW v_course_statistics AS
SELECT c.course_code,
       c.title,
       d.dept_code,
       c.course_level,
       count(DISTINCT s.section_id)                                              AS sections_offered,
       count(e.enrollment_id) FILTER (WHERE e.grade_code IS NOT NULL)            AS students_graded,
       round(avg(g.grade_points), 2)                                             AS average_grade_points,
       round(100.0 * count(*) FILTER (WHERE g.earns_credit)
             / NULLIF(count(*) FILTER (WHERE e.grade_code IS NOT NULL), 0), 1)   AS pass_rate_pct,
       round(100.0 * count(*) FILTER (WHERE e.grade_code IN ('D+', 'D', 'F', 'W'))
             / NULLIF(count(*) FILTER (WHERE e.grade_code IS NOT NULL), 0), 1)   AS dfw_rate_pct
FROM course c
JOIN department d ON d.dept_id = c.dept_id
LEFT JOIN course_section s ON s.course_id = c.course_id
LEFT JOIN enrollment     e ON e.section_id = s.section_id AND e.enrollment_status IN ('COMPLETED', 'WITHDRAWN')
LEFT JOIN grade_scale    g ON g.grade_code = e.grade_code
GROUP BY c.course_code, c.title, d.dept_code, c.course_level;

-- -----------------------------------------------------------------------------
-- V13. Dean's list
-- -----------------------------------------------------------------------------
CREATE VIEW v_deans_list WITH (security_invoker = true) AS
SELECT t.term_code,
       st.student_number,
       p.first_name || ' ' || p.last_name AS student_name,
       pr.program_code,
       ts.term_gpa,
       ts.gpa_credits
FROM term_standing ts
JOIN academic_term t ON t.term_id     = ts.term_id
JOIN student      st ON st.student_id = ts.student_id
JOIN person        p ON p.person_id   = ts.student_id
JOIN program      pr ON pr.program_id = st.program_id
WHERE ts.standing = 'DEANS_LIST';

-- -----------------------------------------------------------------------------
-- MV1. Grade distribution per section (materialized for reporting; refreshed
--      by sp_close_term through fn_refresh_reporting)
-- -----------------------------------------------------------------------------
CREATE MATERIALIZED VIEW mv_grade_distribution AS
SELECT s.section_id,
       t.term_code,
       c.course_code,
       s.section_number,
       ip.last_name                                                  AS instructor,
       count(*)                                                      AS graded,
       count(*) FILTER (WHERE e.grade_code IN ('A', 'A-'))           AS a_grades,
       count(*) FILTER (WHERE e.grade_code IN ('B+', 'B', 'B-'))     AS b_grades,
       count(*) FILTER (WHERE e.grade_code IN ('C+', 'C', 'C-'))     AS c_grades,
       count(*) FILTER (WHERE e.grade_code IN ('D+', 'D'))           AS d_grades,
       count(*) FILTER (WHERE e.grade_code = 'F')                    AS f_grades,
       count(*) FILTER (WHERE e.grade_code = 'W')                    AS withdrawals,
       count(*) FILTER (WHERE e.grade_code NOT IN ('A','A-','B+','B','B-','C+','C','C-','D+','D','F','W')) AS other,
       round(avg(g.grade_points), 2)                                 AS mean_grade_points
FROM course_section s
JOIN academic_term t ON t.term_id   = s.term_id
JOIN course        c ON c.course_id = s.course_id
LEFT JOIN person  ip ON ip.person_id = s.instructor_id
JOIN enrollment    e ON e.section_id = s.section_id AND e.grade_code IS NOT NULL
JOIN grade_scale   g ON g.grade_code = e.grade_code
GROUP BY s.section_id, t.term_code, c.course_code, s.section_number, ip.last_name
WITH NO DATA;

CREATE UNIQUE INDEX uq_mv_grade_distribution ON mv_grade_distribution (section_id);
