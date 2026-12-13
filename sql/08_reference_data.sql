-- =============================================================================
--  Student Enrollment and Academic Records Database
--  File 08 - Reference data that the system itself needs (grading scale)
-- =============================================================================

\set ON_ERROR_STOP on
SET search_path TO academic, public;

INSERT INTO grade_scale
    (grade_code, grade_points, min_percent, is_passing, counts_in_gpa, earns_credit, description,           sort_order)
VALUES
    ('A',  4.00, 93, true,  true,  true,  'Excellent',                1),
    ('A-', 3.70, 90, true,  true,  true,  'Excellent',                2),
    ('B+', 3.30, 87, true,  true,  true,  'Very good',                3),
    ('B',  3.00, 83, true,  true,  true,  'Good',                     4),
    ('B-', 2.70, 80, true,  true,  true,  'Good',                     5),
    ('C+', 2.30, 77, true,  true,  true,  'Satisfactory',             6),
    ('C',  2.00, 73, true,  true,  true,  'Satisfactory',             7),
    ('C-', 1.70, 70, true,  true,  true,  'Below average',            8),
    ('D+', 1.30, 67, true,  true,  true,  'Poor (minimum pass)',      9),
    ('D',  1.00, 60, true,  true,  true,  'Poor (minimum pass)',     10),
    ('F',  0.00,  0, false, true,  false, 'Fail',                    11),
    ('P',  NULL, NULL, true,  false, true,  'Pass (pass/fail course)', 12),
    ('NP', NULL, NULL, false, false, false, 'No pass (pass/fail)',     13),
    ('W',  NULL, NULL, false, false, false, 'Withdrawn',               14),
    ('I',  NULL, NULL, false, false, false, 'Incomplete',              15);
