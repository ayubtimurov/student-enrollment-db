-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 06 - Indexes (physical design)
--
--  PostgreSQL indexes PRIMARY KEY and UNIQUE columns automatically, but NOT
--  foreign keys. Each index below supports a specific join, rule or query:
--  the comment says which. Composite UNIQUE constraints already cover their
--  leading column (e.g. enrollment(student_id, ...) serves lookups by student).
-- =============================================================================

\set ON_ERROR_STOP on
SET search_path TO academic, public;

-- Seat counting in the capacity trigger, class rosters, section overview
CREATE INDEX ix_enrollment_section_status ON enrollment (section_id, enrollment_status);

-- Grade statistics and DFW queries (only graded rows are interesting)
CREATE INDEX ix_enrollment_grade ON enrollment (grade_code) WHERE grade_code IS NOT NULL;

-- Term timetable, clash detection, "sections of term X" (FK term_id)
CREATE INDEX ix_section_term_course ON course_section (term_id, course_id);

-- Instructor workload and instructor clash detection (FK instructor_id)
CREATE INDEX ix_section_instructor_term ON course_section (instructor_id, term_id);

-- Room utilisation and room clash detection (FK room_id)
CREATE INDEX ix_section_room_term ON course_section (room_id, term_id);

-- FIFO waiting list scan
CREATE INDEX ix_waitlist_section_time ON waitlist (section_id, requested_at);

-- "Which courses require course X?" (reverse prerequisite lookup, FK)
CREATE INDEX ix_prereq_prereq_course ON course_prerequisite (prereq_course_id);

-- "Which programmes use course X?" (FK)
CREATE INDEX ix_program_course_course ON program_course (course_id);

-- Foreign keys used in joins and ON DELETE checks
CREATE INDEX ix_student_program      ON student (program_id);
CREATE INDEX ix_student_advisor      ON student (advisor_id);
CREATE INDEX ix_student_admit_term   ON student (admit_term_id);
CREATE INDEX ix_instructor_dept      ON instructor (dept_id);
CREATE INDEX ix_course_dept          ON course (dept_id);
CREATE INDEX ix_program_dept         ON program (dept_id);
CREATE INDEX ix_assessment_score_enr ON assessment_score (enrollment_id);
CREATE INDEX ix_grade_audit_enr      ON grade_audit (enrollment_id);
CREATE INDEX ix_degree_award_program ON degree_award (program_id, term_id);

-- Standing reports per term (dean's list, probation lists)
CREATE INDEX ix_term_standing_term ON term_standing (term_id, standing);

-- Active holds are checked at every registration: tiny partial index
CREATE INDEX ix_hold_active ON student_hold (student_id) WHERE released_on IS NULL;

-- Case-insensitive name search ("find student by name")
CREATE INDEX ix_person_name ON person (lower(last_name), lower(first_name));
