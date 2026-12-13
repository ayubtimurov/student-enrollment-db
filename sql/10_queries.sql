-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 10 - Analytical and operational queries
--  Run with psql (uses \echo and \gset):  psql -d university_records -f sql/10_queries.sql
-- =============================================================================

SET search_path TO academic, public;
\pset footer off
\pset null '-'

SELECT person_id AS demo_student FROM user_account WHERE db_username = 'demo_student' \gset
SELECT term_id AS cur_term FROM academic_term WHERE term_status = 'IN_PROGRESS' \gset
SELECT term_id AS next_term FROM academic_term WHERE term_status = 'REGISTRATION_OPEN' \gset

-- -----------------------------------------------------------------------------
\echo '\n=== Q01. Course catalogue of the CS department with prerequisites (LEFT JOIN + string_agg)'
-- RA: pi_{code,title,credits}(sigma_{dept=CS}(COURSE)) left-outer-join PREREQUISITE
SELECT c.course_code, c.title, c.credits, c.course_level,
       COALESCE(string_agg(p.course_code || ' (' || cp.min_grade || ')', ', ' ORDER BY p.course_code), 'none') AS prerequisites
FROM course c
JOIN department d ON d.dept_id = c.dept_id
LEFT JOIN course_prerequisite cp ON cp.course_id = c.course_id
LEFT JOIN course p ON p.course_id = cp.prereq_course_id
WHERE d.dept_code = 'CS' AND c.course_level < 500
GROUP BY c.course_id
ORDER BY c.course_code;

-- -----------------------------------------------------------------------------
\echo '\n=== Q02. Official transcript of the demo student with running totals (window functions)'
SELECT term_code, course_code, title, credits, grade_code, quality_points, remark,
       sum(credits) FILTER (WHERE grade_code NOT IN ('F','NP','W','I'))
           OVER (ORDER BY term_start, course_code ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_credits
FROM v_transcript
WHERE student_id = :demo_student
ORDER BY term_start, course_code;

-- -----------------------------------------------------------------------------
\echo '\n=== Q03. Term-by-term GPA of the demo student and change versus previous term (LAG)'
SELECT t.term_code, ts.credits_attempted, ts.credits_earned, ts.term_gpa,
       ts.term_gpa - lag(ts.term_gpa) OVER (ORDER BY t.start_date) AS change,
       ts.cumulative_gpa, ts.cumulative_credits, ts.standing
FROM term_standing ts JOIN academic_term t ON t.term_id = ts.term_id
WHERE ts.student_id = :demo_student
ORDER BY t.start_date;

-- -----------------------------------------------------------------------------
\echo '\n=== Q04. Degree audit of the demo student (table function)'
SELECT * FROM fn_degree_audit(:demo_student);

-- -----------------------------------------------------------------------------
\echo '\n=== Q05. Current weekly timetable of the demo student'
SELECT day_name, to_char(start_time, 'HH24:MI') || '-' || to_char(end_time, 'HH24:MI') AS time,
       course_code || '-' || section_number AS section, title, room, instructor
FROM v_student_schedule
WHERE student_id = :demo_student AND term_code = (SELECT term_code FROM academic_term WHERE term_id = :cur_term)
ORDER BY day_of_week, start_time;

-- -----------------------------------------------------------------------------
\echo '\n=== Q06. Class roster (first 15) of the largest letter-graded section running now, with progress so far'
WITH biggest AS (
    SELECT section_id FROM v_section_overview
    WHERE term_status = 'IN_PROGRESS' AND course_code <> 'ENGL100'      -- a letter-graded course
    ORDER BY enrolled DESC, section_id LIMIT 1
)
SELECT c.course_code || '-' || s.section_number AS section, st.student_number,
       p.last_name || ', ' || p.first_name AS student, pr.program_code, e.grading_basis,
       cp.percent_so_far, cp.letter_so_far
FROM biggest b
JOIN course_section s ON s.section_id = b.section_id
JOIN course c ON c.course_id = s.course_id
JOIN enrollment e ON e.section_id = s.section_id AND e.enrollment_status = 'ENROLLED'
JOIN student st ON st.student_id = e.student_id
JOIN person p ON p.person_id = st.student_id
JOIN program pr ON pr.program_id = st.program_id
LEFT JOIN v_current_course_progress cp ON cp.enrollment_id = e.enrollment_id
ORDER BY p.last_name, p.first_name
LIMIT 15;

-- -----------------------------------------------------------------------------
\echo '\n=== Q07. Sections of the next term that are full or nearly full'
SELECT course_code || '-' || section_number AS section, title, instructor, schedule,
       capacity, enrolled, waitlisted, seats_available
FROM v_section_overview
WHERE term_status = 'REGISTRATION_OPEN' AND section_status = 'OPEN'
  AND seats_available <= 3
ORDER BY seats_available, waitlisted DESC, course_code;

-- -----------------------------------------------------------------------------
\echo '\n=== Q08. Waiting lists of the next term (derived FIFO positions)'
SELECT course_code || '-' || section_number AS section, position, student_number,
       to_char(requested_at, 'YYYY-MM-DD HH24:MI') AS requested
FROM v_waitlist_position
ORDER BY course_code, section_number, position;

-- -----------------------------------------------------------------------------
\echo '\n=== Q09. RELATIONAL DIVISION - students who have passed EVERY core course of their programme'
-- RA: pi_{student,program}(PASSED) / pi_{program,course}(CORE)   (double NOT EXISTS)
SELECT st.student_number, p.first_name || ' ' || p.last_name AS student, pr.program_code, st.student_status
FROM student st
JOIN person p ON p.person_id = st.student_id
JOIN program pr ON pr.program_id = st.program_id
WHERE NOT EXISTS (
        SELECT 1 FROM program_course pc
        WHERE pc.program_id = st.program_id AND pc.requirement_type = 'CORE'
          AND NOT EXISTS (
                SELECT 1 FROM v_course_attempt a
                WHERE a.student_id = st.student_id AND a.course_id = pc.course_id AND a.earns_credit))
ORDER BY pr.program_code, st.student_number
LIMIT 20;

-- -----------------------------------------------------------------------------
\echo '\n=== Q10. Top 3 students by cumulative GPA in every programme (DENSE_RANK over partitions)'
SELECT program_code, rnk, student_number, student, cumulative_gpa, credits_earned
FROM (
    SELECT pr.program_code, st.student_number, p.first_name || ' ' || p.last_name AS student,
           g.cumulative_gpa, g.credits_earned,
           dense_rank() OVER (PARTITION BY pr.program_code ORDER BY g.cumulative_gpa DESC) AS rnk
    FROM v_student_gpa g
    JOIN student st ON st.student_id = g.student_id
    JOIN person p ON p.person_id = st.student_id
    JOIN program pr ON pr.program_id = st.program_id
    WHERE g.credits_earned >= 30 AND st.student_status IN ('ACTIVE', 'GRADUATED')
) ranked
WHERE rnk <= 3
ORDER BY program_code, rnk, student_number;

-- -----------------------------------------------------------------------------
\echo '\n=== Q11. GPA distribution per programme (percentile_cont, ordered-set aggregates)'
SELECT pr.program_code,
       count(*)                                                                   AS students,
       round(avg(g.cumulative_gpa), 2)                                            AS mean,
       round(percentile_cont(0.25) WITHIN GROUP (ORDER BY g.cumulative_gpa)::numeric, 2) AS p25,
       round(percentile_cont(0.50) WITHIN GROUP (ORDER BY g.cumulative_gpa)::numeric, 2) AS median,
       round(percentile_cont(0.75) WITHIN GROUP (ORDER BY g.cumulative_gpa)::numeric, 2) AS p75,
       min(g.cumulative_gpa) AS min, max(g.cumulative_gpa) AS max
FROM v_student_gpa g
JOIN student st ON st.student_id = g.student_id
JOIN program pr ON pr.program_id = st.program_id
WHERE g.cumulative_gpa IS NOT NULL
GROUP BY pr.program_code
ORDER BY median DESC;

-- -----------------------------------------------------------------------------
\echo '\n=== Q12. Grade distribution per department (conditional aggregation / pivot)'
SELECT d.dept_code,
       count(*) AS graded,
       round(100.0 * count(*) FILTER (WHERE e.grade_code IN ('A','A-'))      / count(*), 1) AS "A %",
       round(100.0 * count(*) FILTER (WHERE e.grade_code IN ('B+','B','B-')) / count(*), 1) AS "B %",
       round(100.0 * count(*) FILTER (WHERE e.grade_code IN ('C+','C','C-')) / count(*), 1) AS "C %",
       round(100.0 * count(*) FILTER (WHERE e.grade_code IN ('D+','D'))      / count(*), 1) AS "D %",
       round(100.0 * count(*) FILTER (WHERE e.grade_code = 'F')              / count(*), 1) AS "F %",
       round(100.0 * count(*) FILTER (WHERE e.grade_code = 'W')              / count(*), 1) AS "W %",
       round(avg(g.grade_points), 2) AS mean_points
FROM enrollment e
JOIN course_section s ON s.section_id = e.section_id
JOIN course c ON c.course_id = s.course_id
JOIN department d ON d.dept_id = c.dept_id
JOIN grade_scale g ON g.grade_code = e.grade_code
WHERE e.grading_basis = 'GRADED'
GROUP BY d.dept_code
ORDER BY mean_points;

-- -----------------------------------------------------------------------------
\echo '\n=== Q13. "Gatekeeper" courses: highest D/F/W rate (HAVING)'
SELECT course_code, title, students_graded, average_grade_points, pass_rate_pct, dfw_rate_pct
FROM v_course_statistics
WHERE students_graded >= 40
ORDER BY dfw_rate_pct DESC, course_code
LIMIT 10;

-- -----------------------------------------------------------------------------
\echo '\n=== Q14. Enrolment by term and programme with subtotals (GROUPING SETS / ROLLUP)'
SELECT COALESCE(t.term_code, 'ALL TERMS') AS term,
       COALESCE(pr.program_code, '* total *') AS program,
       count(*) AS enrollments,
       count(DISTINCT e.student_id) AS students
FROM enrollment e
JOIN course_section s ON s.section_id = e.section_id
JOIN academic_term t ON t.term_id = s.term_id
JOIN student st ON st.student_id = e.student_id
JOIN program pr ON pr.program_id = st.program_id
WHERE e.enrollment_status <> 'DROPPED' AND t.term_year >= 2025
GROUP BY ROLLUP (t.term_code, pr.program_code)
ORDER BY t.term_code NULLS LAST, pr.program_code NULLS LAST;

-- -----------------------------------------------------------------------------
\echo '\n=== Q15. RECURSIVE query - complete prerequisite chain of CS490 (Capstone Project)'
SELECT depth, prerequisite, title, required_for, min_grade, path
FROM fn_prerequisite_chain('CS490');

-- -----------------------------------------------------------------------------
\echo '\n=== Q16. Courses that unlock the most other courses (reverse recursive closure)'
WITH RECURSIVE unlocks(root, course_id) AS (
    SELECT prereq_course_id, course_id FROM course_prerequisite
  UNION
    SELECT u.root, p.course_id
    FROM unlocks u JOIN course_prerequisite p ON p.prereq_course_id = u.course_id
)
SELECT c.course_code, c.title, count(*) AS courses_depending_on_it
FROM unlocks u JOIN course c ON c.course_id = u.root
GROUP BY c.course_code, c.title
ORDER BY courses_depending_on_it DESC, c.course_code
LIMIT 10;

-- -----------------------------------------------------------------------------
\echo '\n=== Q17. Who may register for CS340 next term? (business-rule function in a query)'
SELECT st.student_number, pr.program_code, r.error_code, COALESCE(r.error_message, 'eligible') AS result
FROM course_section s
JOIN course c ON c.course_id = s.course_id AND c.course_code = 'CS340'
CROSS JOIN student st
JOIN program pr ON pr.program_id = st.program_id
CROSS JOIN LATERAL fn_registration_error(st.student_id, s.section_id) r
WHERE s.term_id = :next_term AND s.section_number = '001'
  AND st.program_id = 1 AND st.student_status = 'ACTIVE'
ORDER BY r.error_code NULLS FIRST, st.student_number
LIMIT 15;

-- -----------------------------------------------------------------------------
\echo '\n=== Q18. Students at risk: on warning/probation AND below C in a running course'
WITH latest AS (
    SELECT DISTINCT ON (ts.student_id) ts.student_id, ts.standing, ts.cumulative_gpa
    FROM term_standing ts JOIN academic_term t ON t.term_id = ts.term_id
    ORDER BY ts.student_id, t.start_date DESC
)
SELECT st.student_number, pr.program_code, l.standing, l.cumulative_gpa,
       cp.course_code, cp.percent_so_far, cp.letter_so_far,
       ap.last_name AS advisor
FROM latest l
JOIN student st ON st.student_id = l.student_id AND st.student_status = 'ACTIVE'
JOIN program pr ON pr.program_id = st.program_id
JOIN v_current_course_progress cp ON cp.student_id = st.student_id
LEFT JOIN person ap ON ap.person_id = st.advisor_id
WHERE l.standing IN ('WARNING', 'PROBATION') AND cp.percent_so_far < 73
ORDER BY cp.percent_so_far
LIMIT 15;

-- -----------------------------------------------------------------------------
\echo '\n=== Q19. CORRELATED SUBQUERY - sections graded clearly above their course average'
SELECT m.term_code, m.course_code || '-' || m.section_number AS section, m.instructor,
       m.graded, m.mean_grade_points,
       (SELECT round(avg(m2.mean_grade_points), 2) FROM mv_grade_distribution m2
         WHERE m2.course_code = m.course_code) AS course_average
FROM mv_grade_distribution m
WHERE m.graded >= 15
  AND m.mean_grade_points > 0.4 + (SELECT avg(m2.mean_grade_points) FROM mv_grade_distribution m2
                                    WHERE m2.course_code = m.course_code)
ORDER BY m.mean_grade_points DESC
LIMIT 10;

-- -----------------------------------------------------------------------------
\echo '\n=== Q20. SET OPERATIONS - this term: in a CS course AND a MATH course (INTERSECT); CS courses taken by non-CS students (EXCEPT)'
SELECT 'CS and MATH course this term' AS question, count(*) AS students FROM (
    SELECT e.student_id FROM enrollment e JOIN course_section s USING (section_id) JOIN course c USING (course_id)
    WHERE s.term_id = :cur_term AND e.enrollment_status = 'ENROLLED' AND c.course_code LIKE 'CS%'
    INTERSECT
    SELECT e.student_id FROM enrollment e JOIN course_section s USING (section_id) JOIN course c USING (course_id)
    WHERE s.term_id = :cur_term AND e.enrollment_status = 'ENROLLED' AND c.course_code LIKE 'MATH%') x
UNION ALL
SELECT 'In a CS course but not a CS student', count(*) FROM (
    SELECT e.student_id FROM enrollment e JOIN course_section s USING (section_id) JOIN course c USING (course_id)
    WHERE s.term_id = :cur_term AND e.enrollment_status = 'ENROLLED' AND c.course_code LIKE 'CS%'
    EXCEPT
    SELECT student_id FROM student WHERE program_id IN (1, 6)) y;

-- -----------------------------------------------------------------------------
\echo '\n=== Q21. Cohort retention and graduation by admission term'
SELECT t.term_code AS cohort, pr.degree_level,
       count(*) AS admitted,
       count(*) FILTER (WHERE st.student_status = 'ACTIVE')    AS active,
       count(*) FILTER (WHERE st.student_status = 'GRADUATED') AS graduated,
       count(*) FILTER (WHERE st.student_status = 'SUSPENDED') AS suspended,
       count(*) FILTER (WHERE st.student_status = 'WITHDRAWN') AS left_university,
       round(100.0 * count(*) FILTER (WHERE st.student_status IN ('ACTIVE','GRADUATED')) / count(*), 1) AS retention_pct
FROM student st
JOIN academic_term t ON t.term_id = st.admit_term_id
JOIN program pr ON pr.program_id = st.program_id
GROUP BY t.term_code, t.start_date, pr.degree_level
ORDER BY t.start_date, pr.degree_level;

-- -----------------------------------------------------------------------------
\echo '\n=== Q22. Time to degree and honours of graduates'
SELECT pr.program_code,
       count(*) AS graduates,
       round(avg((SELECT count(*) FROM term_standing ts WHERE ts.student_id = da.student_id)), 1) AS avg_terms,
       round(avg(da.final_cgpa), 2) AS avg_final_cgpa,
       count(*) FILTER (WHERE da.honors IS NOT NULL) AS with_honors,
       string_agg(DISTINCT da.honors, ', ') AS honours_awarded
FROM degree_award da JOIN program pr ON pr.program_id = da.program_id
GROUP BY pr.program_code
ORDER BY pr.program_code;

-- -----------------------------------------------------------------------------
\echo '\n=== Q23. Instructor workload this term with department subtotals (ROLLUP + GROUPING)'
SELECT CASE WHEN GROUPING(w.dept_code) = 1 THEN 'ALL' ELSE w.dept_code END AS dept,
       CASE WHEN GROUPING(w.instructor) = 1 THEN '-- subtotal --' ELSE w.instructor END AS instructor,
       sum(w.sections) AS sections, sum(w.students) AS students, sum(w.student_credit_hours) AS credit_hours
FROM v_instructor_workload w
WHERE w.term_code = (SELECT term_code FROM academic_term WHERE term_id = :cur_term)
GROUP BY ROLLUP (w.dept_code, w.instructor)
HAVING GROUPING(w.instructor) = 1 OR sum(w.students) >= 45
ORDER BY w.dept_code NULLS LAST, GROUPING(w.instructor), students DESC;

-- -----------------------------------------------------------------------------
\echo '\n=== Q24. Room utilisation this term (share of the 17 weekly slots in use)'
SELECT r.building, r.room_number, r.capacity, r.room_type,
       count(DISTINCT s.section_id) AS sections,
       round(100.0 * count(DISTINCT s.section_id) / 17, 1) AS slot_use_pct,
       round(avg(s.capacity::numeric / r.capacity) * 100, 1) AS avg_seat_fill_pct
FROM classroom r
LEFT JOIN course_section s ON s.room_id = r.room_id AND s.term_id = :cur_term AND s.section_status <> 'CANCELLED'
GROUP BY r.room_id
ORDER BY slot_use_pct DESC, r.building, r.room_number;

-- -----------------------------------------------------------------------------
\echo '\n=== Q25. Advisors: number of active advisees and their average GPA (LEFT JOIN + COALESCE)'
SELECT p.first_name || ' ' || p.last_name AS advisor, d.dept_code, i.academic_rank,
       count(st.student_id) AS active_advisees,
       COALESCE(round(avg(g.cumulative_gpa), 2), 0) AS advisees_avg_gpa,
       count(*) FILTER (WHERE vp.latest_standing IN ('WARNING','PROBATION')) AS advisees_at_risk
FROM instructor i
JOIN person p ON p.person_id = i.instructor_id
JOIN department d ON d.dept_id = i.dept_id
LEFT JOIN student st ON st.advisor_id = i.instructor_id AND st.student_status = 'ACTIVE'
LEFT JOIN v_student_gpa g ON g.student_id = st.student_id
LEFT JOIN v_student_profile vp ON vp.student_id = st.student_id
GROUP BY i.instructor_id, p.first_name, p.last_name, d.dept_code, i.academic_rank
HAVING count(st.student_id) > 0
ORDER BY active_advisees DESC
LIMIT 10;

-- -----------------------------------------------------------------------------
\echo '\n=== Q26. LATERAL - the 3 most popular free electives of every undergraduate programme'
SELECT pr.program_code, top.course_code, top.title, top.students
FROM program pr
CROSS JOIN LATERAL (
    SELECT c.course_code, c.title, count(DISTINCT e.student_id) AS students
    FROM enrollment e
    JOIN student st ON st.student_id = e.student_id AND st.program_id = pr.program_id
    JOIN course_section s ON s.section_id = e.section_id
    JOIN course c ON c.course_id = s.course_id
    WHERE e.enrollment_status IN ('COMPLETED', 'ENROLLED')
      AND NOT EXISTS (SELECT 1 FROM program_course pc
                      WHERE pc.program_id = pr.program_id AND pc.course_id = c.course_id)
    GROUP BY c.course_code, c.title
    ORDER BY students DESC, c.course_code
    LIMIT 3) top
WHERE pr.degree_level <> 'MSc'
ORDER BY pr.program_code, top.students DESC;

-- -----------------------------------------------------------------------------
\echo '\n=== Q27. Dean''s list and probation counts per term (from the official standing record)'
SELECT t.term_code,
       count(*) AS students,
       count(*) FILTER (WHERE ts.standing = 'DEANS_LIST') AS deans_list,
       count(*) FILTER (WHERE ts.standing = 'GOOD')       AS good,
       count(*) FILTER (WHERE ts.standing = 'WARNING')    AS warning,
       count(*) FILTER (WHERE ts.standing = 'PROBATION')  AS probation,
       count(*) FILTER (WHERE ts.standing = 'SUSPENSION') AS suspension,
       round(avg(ts.term_gpa), 2) AS avg_term_gpa
FROM term_standing ts JOIN academic_term t ON t.term_id = ts.term_id
GROUP BY t.term_code, t.start_date
ORDER BY t.start_date;

-- -----------------------------------------------------------------------------
\echo '\n=== Q28. JSON export of a transcript (for a web portal / API)'
SELECT jsonb_pretty(jsonb_build_object(
    'student_number', st.student_number,
    'name', p.first_name || ' ' || p.last_name,
    'program', pr.program_name || ' (' || pr.degree_level || ')',
    'cumulative_gpa', fn_cumulative_gpa(st.student_id),
    'terms', (SELECT jsonb_agg(jsonb_build_object('term', x.term_code, 'courses', x.courses) ORDER BY x.term_start)
              FROM (SELECT term_code, term_start,
                           jsonb_agg(jsonb_build_object('course', course_code, 'credits', credits, 'grade', grade_code)
                                     ORDER BY course_code) AS courses
                    FROM v_transcript WHERE student_id = st.student_id
                    GROUP BY term_code, term_start) x))) AS transcript_json
FROM student st
JOIN person p ON p.person_id = st.student_id
JOIN program pr ON pr.program_id = st.program_id
WHERE st.student_id = (SELECT student_id FROM degree_award ORDER BY final_cgpa DESC, student_id LIMIT 1);

-- -----------------------------------------------------------------------------
\echo '\n=== Q29. Audit trail of grade changes'
SELECT ga.audit_id, st.student_number, c.course_code, t.term_code, ga.old_grade, ga.new_grade,
       ga.changed_by, to_char(ga.changed_at, 'YYYY-MM-DD HH24:MI') AS changed_at, ga.reason
FROM grade_audit ga
JOIN enrollment e ON e.enrollment_id = ga.enrollment_id
JOIN student st ON st.student_id = e.student_id
JOIN course_section s ON s.section_id = e.section_id
JOIN course c ON c.course_id = s.course_id
JOIN academic_term t ON t.term_id = s.term_id
ORDER BY ga.audit_id;

-- -----------------------------------------------------------------------------
\echo '\n=== Q30. Data-quality check: SQL function and set-based view agree for every student'
SELECT count(*) AS students_checked,
       count(*) FILTER (WHERE g.cumulative_gpa IS DISTINCT FROM fn_cumulative_gpa(g.student_id)) AS gpa_mismatches,
       count(*) FILTER (WHERE g.credits_earned <> fn_credits_earned(g.student_id))               AS credit_mismatches
FROM v_student_gpa g;
