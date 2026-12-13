# Student Enrollment and Academic Records Database

Course project for **Modeling and Database Systems**: the design and implementation of a relational database for
student enrollment and academic records. The project covers requirements, the ER model, the relational schema,
normalisation, the PostgreSQL implementation, security, concurrency, sample data, queries and tests.

**Report:** [docs/Project_Report.pdf](docs/Project_Report.pdf) (the HTML version is
[docs/Project_Report.html](docs/Project_Report.html)).
The title page is generated from `docs/report_template.html`. After editing it, run
`python3 scripts/build_report.py` to regenerate the HTML and the PDF.

## Features

| Area | Implementation |
|---|---|
| Conceptual model | Chen ER diagram with a weak entity (SECTION_MEETING), an overlapping and partial ISA (PERSON → STUDENT / INSTRUCTOR), a recursive M:N relationship (prerequisites), associative entities and a circular 1:1/1:N relationship |
| Logical model | 22 tables in BCNF/4NF, 35 foreign keys, with surrogate keys and the natural keys kept as UNIQUE |
| Integrity | 4 domains, 72 CHECK constraints, an EXCLUDE constraint (terms never overlap), partial and expression unique indexes, a deferrable FK and generated columns |
| Business rules | 10 triggers, 24 functions and 6 stored procedures. They cover prerequisites (with cycle detection), timetable clashes, room and instructor double-booking, credit limits, holds, add/drop and withdrawal deadlines, the enrollment state machine, grade posting, weighted assessments, GPA with grade replacement, academic standing (Dean's list, warning, probation, suspension), term closing, degree audit and honours |
| Waiting lists | FIFO queue whose position is derived. A freed seat, or extra capacity, promotes the next student automatically |
| Concurrency | A section-row lock (`SELECT … FOR UPDATE`) makes overbooking impossible. A demo runs two live sessions that compete for the last seat |
| Security | 4 group roles, column-level privileges, 31 row-level-security policies on 9 tables, `security_invoker` views and an append-only grade audit trail |
| Reporting | 13 views, 1 materialized view and 30 analytical queries (window functions, recursive CTEs, relational division, GROUPING SETS/ROLLUP, LATERAL, INTERSECT/EXCEPT, JSON) |
| Data | A deterministic simulation of 10 terms at a fictional university: 467 students, 918 sections, 10,470 enrollments, about 22,000 rows in total |
| Tests | 85 automated tests covering constraints, triggers, the registration workflow, grading, security and consistency. All pass |

## Quick start

You need PostgreSQL 16 or newer (`psql` on the PATH) and Bash. Python 3 is only needed to regenerate the data,
the diagrams or the report.

To use an existing server, connect as a user who may create databases and roles:

```bash
export PGHOST=localhost PGPORT=5432 PGUSER=postgres PGPASSWORD=yourpassword
./scripts/build_database.sh --tests
```

Alternatively, start a throw-away PostgreSQL 18 container (podman or docker) on 127.0.0.1:5433 and build into it:

```bash
./scripts/build_database.sh --container --tests
```

A build takes about 20 seconds. It creates the database `university_records` (schema `academic`) and writes the
results to `output/`:

| File | Content |
|---|---|
| `output/row_counts.txt` | Exact row count of every table |
| `output/object_inventory.txt` | Number of tables, views, functions, triggers, constraints, indexes, policies and roles |
| `output/test_results.txt` | Test suite result (85/85 PASS) |
| `output/query_results.txt` | Output of the 30 analytical queries |
| `output/index_benchmark.txt` | `EXPLAIN ANALYZE` plans with and without the key indexes |
| `output/concurrency_demo.txt` | Two concurrent sessions competing for the last seat |

To try the database as a student (row-level security applies):

```sql
\c university_records
SET search_path TO academic;
SET ROLE demo_student;
SELECT * FROM v_transcript;                 -- only the demo student's own transcript
SELECT * FROM fn_degree_audit(fn_current_person_id());
CALL sp_register_student(fn_current_person_id(), <section_id>, NULL);
RESET ROLE;
```

## Project structure

```
sql/
  00_create_database.sql     database
  01_schema.sql              domains, tables, keys, constraints
  02_functions.sql           GPA, business-rule, audit and security functions
  03_triggers.sql            triggers
  04_procedures.sql          register / drop / swap / final grades / close term / award degree
  05_views.sql               views and the materialized view
  06_indexes.sql             secondary indexes
  07_security.sql            roles, privileges, row-level security
  08_reference_data.sql      grade scale
  09_sample_data.sql         generated data (closes terms and awards degrees through the procedures)
  10_queries.sql             30 analytical queries
  11_tests.sql               test suite (runs in a transaction that is rolled back)
  12_index_benchmark.sql     index experiments
  13_object_inventory.sql    object counts
scripts/
  build_database.sh          one-command build: --container, --tests
  concurrency_demo.sh        last-seat race demo
  generate_data.py           deterministic data generator (seed 20261213)
  draw_diagrams.py           ER diagrams -> docs/diagrams/*.svg
  build_report.py            report -> docs/Project_Report.html / .pdf
docs/
  Project_Report.pdf         final report
  Project_Report.html
  report_template.html       report source
  diagrams/                  er_conceptual.svg/.png, er_logical.svg/.png
output/                      results of the last build
```

## Diagrams

Conceptual ER model (Chen notation):

![Conceptual ER diagram](docs/diagrams/er_conceptual.png)

Logical schema (crow's foot notation):

![Logical schema](docs/diagrams/er_logical.png)

## Regenerating

```bash
python3 scripts/generate_data.py     # sql/09_sample_data.sql
python3 scripts/draw_diagrams.py     # docs/diagrams/*.svg (PNG versions were rendered with headless Chromium)
python3 scripts/build_report.py      # docs/Project_Report.html and .pdf (needs Chromium for the PDF)
```

All people, e-mail addresses (`*.northbridge.example.edu`) and phone numbers in the sample data are fictitious.
