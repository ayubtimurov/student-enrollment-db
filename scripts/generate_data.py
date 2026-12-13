#!/usr/bin/env python3
"""
Generate deterministic, internally consistent sample data for the
Student Enrollment and Academic Records database.

The generator SIMULATES a fictional university ("Northbridge University")
term by term from Fall 2022 (first cohort) to Spring 2027 (registration open):
  * students choose courses by programme requirements, prerequisites and level,
  * sections are opened according to demand and scheduled without room,
    instructor or student timetable clashes,
  * grades follow each student's (hidden) ability,
  * academic standing, suspensions, drop-outs and graduations are simulated
    with exactly the rules implemented in the database, so that the SQL
    procedures run afterwards (sp_close_term, sp_award_degree) agree with it.

Output: sql/09_sample_data.sql   (pure SQL, no Python needed to load it)
Usage : python3 scripts/generate_data.py [output_path]
"""
import math
import random
import sys
from collections import defaultdict
from datetime import date, datetime, time, timedelta
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path

RNG = random.Random(20261213)
OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent / "sql" / "09_sample_data.sql"

D = Decimal
TWO = D("0.01")


def r2(x: Decimal) -> Decimal:
    """Round like PostgreSQL numeric round(x, 2) (half away from zero)."""
    return x.quantize(TWO, rounding=ROUND_HALF_UP)


# =============================================================================
# 1. Grade scale (must match sql/08_reference_data.sql)
# =============================================================================
#        code: (points, passing, counts_in_gpa, earns_credit)
GRADES = {
    "A": (D("4.00"), True, True, True), "A-": (D("3.70"), True, True, True),
    "B+": (D("3.30"), True, True, True), "B": (D("3.00"), True, True, True),
    "B-": (D("2.70"), True, True, True), "C+": (D("2.30"), True, True, True),
    "C": (D("2.00"), True, True, True), "C-": (D("1.70"), True, True, True),
    "D+": (D("1.30"), True, True, True), "D": (D("1.00"), True, True, True),
    "F": (D("0.00"), False, True, False), "P": (None, True, False, True),
    "NP": (None, False, False, False), "W": (None, False, False, False),
    "I": (None, False, False, False),
}
CUTOFFS = [("A", 93), ("A-", 90), ("B+", 87), ("B", 83), ("B-", 80), ("C+", 77),
           ("C", 73), ("C-", 70), ("D+", 67), ("D", 60), ("F", 0)]


def letter(pct: float) -> str:
    for g, m in CUTOFFS:
        if pct >= m:
            return g
    return "F"


# =============================================================================
# 2. Calendar
# =============================================================================
def monday_on_or_after(d: date) -> date:
    return d + timedelta(days=(7 - d.weekday()) % 7)


TERMS = []  # dicts
for i, (year, season) in enumerate([(2022, "Fall"), (2023, "Spring"), (2023, "Fall"), (2024, "Spring"),
                                    (2024, "Fall"), (2025, "Spring"), (2025, "Fall"), (2026, "Spring"),
                                    (2026, "Fall"), (2027, "Spring")]):
    start = monday_on_or_after(date(year, 8, 25) if season == "Fall" else date(year, 1, 14))
    end = start + timedelta(days=109)
    TERMS.append(dict(
        id=i + 1, idx=i, year=year, season=season,
        code=f"{year}{'FA' if season == 'Fall' else 'SP'}",
        start=start, end=end, add_drop=start + timedelta(days=11), withdrawal=start + timedelta(days=67),
        status="GRADING" if i <= 7 else ("IN_PROGRESS" if i == 8 else "REGISTRATION_OPEN"),
    ))
CURRENT = 8      # 2026FA  in progress
NEXT = 9         # 2027SP  registration open
LAST_CLOSED = 7  # 2026SP

# =============================================================================
# 3. Organisation: departments, rooms, programmes, courses
# =============================================================================
DEPTS = [
    (1, "CS", "Computer Science", "Faculty of Engineering and Computing", "Turing Hall", "+1 (555) 010-1000", 1998),
    (2, "MATH", "Mathematics", "Faculty of Science", "Gauss Building", "+1 (555) 010-2000", 1961),
    (3, "PHYS", "Physics", "Faculty of Science", "Curie Center", "+1 (555) 010-3000", 1961),
    (4, "BUS", "Business Administration", "School of Business", "Smith Hall", "+1 (555) 010-4000", 1975),
    (5, "ECON", "Economics", "School of Business", "Keynes Hall", "+1 (555) 010-5000", 1975),
    (6, "ENGL", "English and Communication", "Faculty of Humanities", "Austen Hall", "+1 (555) 010-6000", 1958),
]
DEPT_ID = {d[1]: d[0] for d in DEPTS}
DEPT_BUILDING = {d[0]: d[4] for d in DEPTS}

ROOMS = [  # building, number, capacity, type
    ("Turing Hall", "101", 120, "AUDITORIUM"), ("Turing Hall", "201", 60, "LECTURE"), ("Turing Hall", "202", 45, "LECTURE"),
    ("Turing Hall", "210", 40, "LAB"), ("Turing Hall", "305", 25, "SEMINAR"),
    ("Gauss Building", "G01", 80, "LECTURE"), ("Gauss Building", "112", 45, "LECTURE"), ("Gauss Building", "114", 40, "LECTURE"),
    ("Gauss Building", "220", 30, "SEMINAR"),
    ("Curie Center", "C10", 60, "LECTURE"), ("Curie Center", "C21", 40, "LAB"), ("Curie Center", "C22", 30, "SEMINAR"),
    ("Smith Hall", "100", 100, "AUDITORIUM"), ("Smith Hall", "204", 50, "LECTURE"), ("Smith Hall", "206", 40, "LECTURE"),
    ("Smith Hall", "310", 30, "SEMINAR"),
    ("Keynes Hall", "K11", 50, "LECTURE"), ("Keynes Hall", "K12", 40, "LECTURE"), ("Keynes Hall", "K20", 25, "SEMINAR"),
    ("Austen Hall", "A01", 45, "LECTURE"), ("Austen Hall", "A02", 35, "LECTURE"), ("Austen Hall", "A15", 25, "SEMINAR"),
]

# (code, title, credits, [(prereq, min_grade), ...])
COURSES = [
    # --- Computer Science
    ("CS101", "Introduction to Programming", 4, []),
    ("CS102", "Object-Oriented Programming", 4, [("CS101", "C")]),
    ("CS201", "Data Structures", 3, [("CS102", "C")]),
    ("CS210", "Computer Organization", 3, [("CS101", "D")]),
    ("CS220", "Database Systems", 3, [("CS201", "D")]),
    ("CS230", "Web Development", 3, [("CS101", "D")]),
    ("CS301", "Design and Analysis of Algorithms", 3, [("CS201", "C"), ("MATH110", "D")]),
    ("CS310", "Operating Systems", 3, [("CS201", "D"), ("CS210", "D")]),
    ("CS320", "Software Engineering", 3, [("CS201", "D")]),
    ("CS330", "Computer Networks", 3, [("CS210", "D")]),
    ("CS340", "Advanced Database Systems", 3, [("CS220", "C")]),
    ("CS350", "Artificial Intelligence", 3, [("CS201", "D"), ("MATH220", "D")]),
    ("CS360", "Computer Security", 3, [("CS330", "D")]),
    ("CS410", "Machine Learning", 3, [("CS350", "D"), ("MATH210", "D")]),
    ("CS420", "Distributed Systems", 3, [("CS310", "D"), ("CS330", "D")]),
    ("CS430", "Compiler Construction", 3, [("CS301", "D")]),
    ("CS490", "Capstone Project", 4, [("CS320", "C")]),
    ("CS501", "Research Methods in Computing", 3, []),
    ("CS510", "Advanced Algorithms", 3, []),
    ("CS520", "Distributed Database Systems", 3, []),
    ("CS530", "Cloud Computing", 3, []),
    ("CS540", "Deep Learning", 3, []),
    ("CS610", "Advanced Machine Learning", 3, [("CS540", "B")]),
    ("CS620", "Big Data Systems", 3, [("CS520", "B-")]),
    ("CS630", "Advanced Computer Security", 3, []),
    ("CS690", "Master's Thesis in Computer Science", 6, [("CS501", "B")]),
    # --- Mathematics
    ("MATH101", "Calculus I", 4, []),
    ("MATH102", "Calculus II", 4, [("MATH101", "C-")]),
    ("MATH110", "Discrete Mathematics", 3, []),
    ("MATH150", "Statistics for Business and Economics", 3, []),
    ("MATH201", "Multivariable Calculus", 4, [("MATH102", "C-")]),
    ("MATH210", "Linear Algebra", 3, [("MATH101", "D")]),
    ("MATH220", "Probability and Statistics", 3, [("MATH102", "D")]),
    ("MATH230", "Differential Equations", 3, [("MATH102", "D")]),
    ("MATH301", "Real Analysis", 3, [("MATH201", "C")]),
    ("MATH310", "Abstract Algebra", 3, [("MATH210", "C")]),
    ("MATH320", "Numerical Methods", 3, [("MATH210", "D"), ("CS101", "D")]),
    ("MATH330", "Mathematical Statistics", 3, [("MATH220", "C")]),
    ("MATH340", "Optimization", 3, [("MATH210", "D")]),
    ("MATH410", "Complex Analysis", 3, [("MATH301", "D")]),
    ("MATH420", "Topology", 3, [("MATH301", "D")]),
    ("MATH490", "Mathematics Seminar", 3, [("MATH301", "D")]),
    ("MATH510", "Statistical Learning", 3, []),
    ("MATH520", "Applied Probability", 3, []),
    ("MATH530", "Data Visualization", 3, []),
    ("MATH610", "Bayesian Statistics", 3, [("MATH520", "B-")]),
    ("MATH620", "Time Series Analysis", 3, [("MATH510", "B-")]),
    ("MATH690", "Master's Thesis in Data Science", 6, [("MATH510", "B")]),
    # --- Physics
    ("PHYS101", "Physics I: Mechanics", 4, []),
    ("PHYS102", "Physics II: Electricity and Magnetism", 4, [("PHYS101", "C-"), ("MATH101", "D")]),
    ("PHYS201", "Modern Physics", 3, [("PHYS102", "D")]),
    ("PHYS210", "Thermodynamics", 3, [("PHYS101", "D"), ("MATH102", "D")]),
    ("PHYS220", "Waves and Optics", 3, [("PHYS102", "D")]),
    ("PHYS301", "Classical Mechanics", 3, [("PHYS201", "D"), ("MATH230", "D")]),
    ("PHYS310", "Quantum Mechanics I", 3, [("PHYS201", "C"), ("MATH210", "D")]),
    ("PHYS320", "Electromagnetic Theory", 3, [("PHYS102", "C"), ("MATH201", "D")]),
    ("PHYS330", "Statistical Physics", 3, [("PHYS210", "D")]),
    ("PHYS410", "Quantum Mechanics II", 3, [("PHYS310", "C")]),
    ("PHYS420", "Solid State Physics", 3, [("PHYS310", "D")]),
    ("PHYS430", "Computational Physics", 3, [("PHYS301", "D"), ("CS101", "D")]),
    ("PHYS490", "Physics Laboratory Project", 4, [("PHYS301", "D")]),
    # --- Business
    ("BUS101", "Introduction to Business", 3, []),
    ("BUS110", "Financial Accounting", 3, []),
    ("BUS201", "Managerial Accounting", 3, [("BUS110", "C-")]),
    ("BUS210", "Principles of Marketing", 3, [("BUS101", "D")]),
    ("BUS220", "Organizational Behavior", 3, [("BUS101", "D")]),
    ("BUS230", "Business Law", 3, []),
    ("BUS301", "Corporate Finance", 3, [("BUS110", "C"), ("ECON101", "D")]),
    ("BUS310", "Operations Management", 3, [("MATH150", "D")]),
    ("BUS320", "Human Resource Management", 3, [("BUS220", "D")]),
    ("BUS330", "Marketing Research", 3, [("BUS210", "D"), ("MATH150", "D")]),
    ("BUS340", "Entrepreneurship", 3, [("BUS210", "D")]),
    ("BUS410", "Strategic Management", 3, [("BUS301", "D"), ("BUS210", "D")]),
    ("BUS420", "International Business", 3, [("ECON102", "D")]),
    ("BUS490", "Business Capstone", 3, [("BUS410", "C")]),
    # --- Economics
    ("ECON101", "Principles of Microeconomics", 3, []),
    ("ECON102", "Principles of Macroeconomics", 3, []),
    ("ECON201", "Intermediate Microeconomics", 3, [("ECON101", "C-"), ("MATH101", "D")]),
    ("ECON202", "Intermediate Macroeconomics", 3, [("ECON102", "C-")]),
    ("ECON210", "Introductory Econometrics", 3, [("MATH150", "D")]),
    ("ECON301", "Applied Econometrics", 3, [("ECON210", "C")]),
    ("ECON310", "Public Economics", 3, [("ECON201", "D")]),
    ("ECON320", "International Trade", 3, [("ECON201", "D")]),
    ("ECON330", "Labor Economics", 3, [("ECON201", "D")]),
    ("ECON340", "Money and Banking", 3, [("ECON202", "D")]),
    ("ECON410", "Development Economics", 3, [("ECON202", "D")]),
    ("ECON420", "Game Theory", 3, [("ECON201", "D"), ("MATH210", "D")]),
    ("ECON490", "Economics Research Seminar", 3, [("ECON301", "D")]),
    # --- English and Communication
    ("ENGL100", "First-Year Seminar", 1, []),
    ("ENGL101", "Academic Writing", 3, []),
    ("ENGL102", "Research Writing", 3, [("ENGL101", "D")]),
    ("ENGL201", "Professional Communication", 3, [("ENGL101", "D")]),
    ("ENGL210", "Public Speaking", 3, []),
    ("ENGL220", "World Literature", 3, []),
    ("ENGL301", "Technical Writing", 3, [("ENGL102", "D")]),
    ("ENGL310", "Critical Thinking and Argumentation", 3, [("ENGL101", "D")]),
]
PASS_FAIL_COURSES = {"ENGL100"}

COURSE = {}
for cid, (code, title, cr, pre) in enumerate(COURSES, start=1):
    prefix = "".join(ch for ch in code if ch.isalpha())
    COURSE[code] = dict(id=cid, code=code, title=title, credits=D(cr), prereqs=pre,
                        dept=DEPT_ID[prefix], level=int(code[-3]) * 100,
                        difficulty=RNG.uniform(-3.5, 3.0))

DESCRIPTIONS = {
    "CS220": "Conceptual, logical and physical database design; the relational model, SQL, normalisation, transactions.",
    "CS340": "Query processing and optimisation, concurrency control, recovery and distributed databases.",
    "CS101": "Problem solving, algorithms and programming fundamentals in Python.",
    "ENGL100": "Pass/fail orientation seminar on study skills and academic integrity.",
}

# programmes: code, name, level, dept, credits, upper_from, min_upper, min_cgpa, max_term, duration, core, electives
PROGRAMS = [
    (1, "BSC-CS", "Computer Science", "BSc", "CS", 120, 300, 36, "2.00", 18, 8,
     [("ENGL100", 1), ("ENGL101", 1), ("CS101", 1), ("MATH101", 1), ("MATH110", 1), ("CS102", 2), ("MATH102", 2),
      ("CS201", 3), ("CS210", 3), ("MATH210", 3), ("CS220", 4), ("MATH220", 4), ("CS301", 5), ("CS310", 5),
      ("CS320", 6), ("CS330", 6), ("CS490", 8)],
     ["CS230", "CS340", "CS350", "CS360", "CS410", "CS420", "CS430", "MATH320", "ENGL301"]),
    (2, "BSC-MATH", "Mathematics", "BSc", "MATH", 120, 300, 30, "2.00", 18, 8,
     [("ENGL100", 1), ("ENGL101", 1), ("MATH101", 1), ("MATH110", 1), ("CS101", 2), ("MATH102", 2), ("MATH210", 3),
      ("MATH201", 3), ("MATH220", 4), ("MATH230", 4), ("MATH301", 5), ("MATH310", 5), ("MATH330", 6), ("MATH490", 8)],
     ["MATH320", "MATH340", "MATH410", "MATH420", "CS201", "PHYS101", "ECON101"]),
    (3, "BSC-PHYS", "Physics", "BSc", "PHYS", 120, 300, 30, "2.00", 18, 8,
     [("ENGL100", 1), ("ENGL101", 1), ("PHYS101", 1), ("MATH101", 1), ("PHYS102", 2), ("MATH102", 2), ("PHYS201", 3),
      ("PHYS210", 3), ("MATH201", 3), ("MATH210", 4), ("MATH230", 4), ("PHYS301", 5), ("PHYS310", 5), ("PHYS320", 6),
      ("PHYS490", 8)],
     ["PHYS220", "PHYS330", "PHYS410", "PHYS420", "PHYS430", "CS101", "MATH320"]),
    (4, "BBA", "Business Administration", "BBA", "BUS", 120, 300, 30, "2.00", 18, 8,
     [("ENGL100", 1), ("ENGL101", 1), ("BUS101", 1), ("BUS110", 1), ("ECON101", 1), ("MATH150", 2), ("ECON102", 2),
      ("BUS201", 3), ("BUS210", 3), ("BUS220", 3), ("BUS230", 4), ("ENGL201", 4), ("BUS301", 5), ("BUS310", 5),
      ("BUS410", 7), ("BUS490", 8)],
     ["BUS320", "BUS330", "BUS340", "BUS420", "ECON201", "ENGL210"]),
    (5, "BSC-ECON", "Economics", "BSc", "ECON", 120, 300, 30, "2.00", 18, 8,
     [("ENGL100", 1), ("ENGL101", 1), ("ECON101", 1), ("ECON102", 1), ("MATH101", 2), ("MATH150", 2), ("ECON201", 3),
      ("ECON202", 3), ("ECON210", 4), ("MATH210", 4), ("ECON301", 5), ("ECON310", 6), ("ECON340", 6), ("ECON490", 8)],
     ["ECON320", "ECON330", "ECON410", "ECON420", "BUS301", "MATH220"]),
    (6, "MSC-CS", "Computer Science", "MSc", "CS", 36, 600, 12, "3.00", 12, 4,
     [("CS501", 1), ("CS510", 1), ("CS520", 2), ("CS610", 3), ("CS690", 4)],
     ["CS530", "CS540", "CS620", "CS630", "MATH510"]),
    (7, "MSC-DS", "Data Science", "MSc", "MATH", 36, 600, 12, "3.00", 12, 4,
     [("MATH510", 1), ("MATH520", 1), ("CS520", 2), ("MATH610", 3), ("MATH620", 3), ("MATH690", 4)],
     ["CS540", "CS620", "MATH530", "CS530"]),
]
PROG = {}
for p in PROGRAMS:
    pid, code, name, lvl, dept, cr, upf, upm, mcg, mx, dur, core, elec = p
    PROG[pid] = dict(id=pid, code=code, name=name, level=lvl, dept=DEPT_ID[dept], credits=D(cr), upper_from=upf,
                     min_upper=D(upm), min_cgpa=D(mcg), max_term=D(mx), duration=dur,
                     core={c: t for c, t in core}, electives=elec, grad=lvl in ("MSc", "MBA", "PhD"))

# =============================================================================
# 4. People
# =============================================================================
FIRST_F = ["Emma", "Olivia", "Ava", "Sophia", "Mia", "Amelia", "Harper", "Evelyn", "Abigail", "Emily", "Ella",
           "Sofia", "Avery", "Scarlett", "Grace", "Chloe", "Victoria", "Aria", "Lily", "Aisha", "Fatima", "Zainab",
           "Mariam", "Leila", "Yasmin", "Nadia", "Amina", "Sara", "Hana", "Mei", "Yuki", "Sakura", "Priya", "Ananya",
           "Diya", "Isabela", "Camila", "Valentina", "Lucia", "Elena", "Anna", "Maria", "Ingrid", "Freya", "Chiara",
           "Giulia", "Zeynep", "Elif", "Dilnoza", "Madina", "Kamila", "Aigerim", "Malika", "Nilufar", "Shahnoza",
           "Ruth", "Naomi", "Esther", "Adaeze", "Ama"]
FIRST_M = ["Liam", "Noah", "Oliver", "Elijah", "James", "William", "Benjamin", "Lucas", "Henry", "Alexander",
           "Mason", "Michael", "Ethan", "Daniel", "Jacob", "Logan", "Jackson", "Sebastian", "Jack", "Aiden", "Omar",
           "Ali", "Yusuf", "Ibrahim", "Hamza", "Karim", "Tariq", "Arjun", "Rohan", "Vikram", "Wei", "Jun", "Hiroshi",
           "Kenji", "Minjun", "Mateo", "Santiago", "Diego", "Luca", "Marco", "Lukas", "Jonas", "Emre", "Mehmet",
           "Timur", "Rustam", "Aziz", "Bekzod", "Sardor", "Daniyar", "Arman", "Nikolai", "Ivan", "Dmitri", "Kwame",
           "Kofi", "Chinedu", "Tunde", "Samuel", "David"]
LAST = ["Smith", "Johnson", "Williams", "Brown", "Jones", "Garcia", "Miller", "Davis", "Rodriguez", "Martinez",
        "Hernandez", "Lopez", "Gonzalez", "Wilson", "Anderson", "Thomas", "Taylor", "Moore", "Jackson", "Martin",
        "Lee", "Thompson", "White", "Harris", "Clark", "Lewis", "Robinson", "Walker", "Young", "Allen", "King",
        "Wright", "Scott", "Torres", "Nguyen", "Hill", "Flores", "Green", "Adams", "Nelson", "Baker", "Hall",
        "Rivera", "Campbell", "Mitchell", "Carter", "Roberts", "Khan", "Ahmed", "Hassan", "Rahman", "Karimov",
        "Yusupov", "Aliyev", "Nazarov", "Rakhimov", "Sultanov", "Petrov", "Ivanov", "Kowalski", "Novak", "Muller",
        "Schmidt", "Fischer", "Rossi", "Bianchi", "Ferrari", "Dubois", "Moreau", "Silva", "Santos", "Costa",
        "Oliveira", "Yilmaz", "Kaya", "Demir", "Chen", "Wang", "Li", "Zhang", "Liu", "Tanaka", "Suzuki", "Sato",
        "Kim", "Park", "Choi", "Patel", "Sharma", "Singh", "Gupta", "Okafor", "Mensah", "Adeyemi", "Mwangi",
        "Murphy", "Kelly", "Abdullaev", "Tursunov", "Ismoilov"]
PLACES = [("US", ["Boston", "Chicago", "Seattle", "Austin", "Denver", "Atlanta", "Portland", "Phoenix"], 50),
          ("CA", ["Toronto", "Vancouver"], 4), ("GB", ["London", "Manchester"], 3), ("UZ", ["Tashkent", "Samarkand"], 5),
          ("KZ", ["Almaty", "Astana"], 3), ("IN", ["Mumbai", "Bangalore"], 5), ("CN", ["Shanghai", "Beijing"], 5),
          ("DE", ["Berlin", "Munich"], 3), ("NG", ["Lagos", "Abuja"], 3), ("BR", ["Sao Paulo"], 2),
          ("TR", ["Istanbul", "Ankara"], 3), ("KR", ["Seoul"], 3), ("JP", ["Tokyo"], 2), ("FR", ["Paris"], 2)]


def random_place():
    total = sum(w for _, _, w in PLACES)
    x = RNG.uniform(0, total)
    for cc, cities, w in PLACES:
        if x <= w:
            return cc, RNG.choice(cities)
        x -= w
    return "US", "Boston"


used_emails = set()


def make_email(first, last, domain):
    base = f"{first}.{last}".lower()
    e, n = f"{base}@{domain}", 2
    while e in used_emails:
        e, n = f"{base}{n}@{domain}", n + 1
    used_emails.add(e)
    return e


def phone():
    return f"+1 (555) {RNG.randint(200, 989):03d}-{RNG.randint(0, 9999):04d}"


persons = []      # dicts
instructors = []  # dicts
students = {}     # id -> dict

# --- instructors (person_id 1..)
INSTR_PER_DEPT = {"CS": 14, "MATH": 12, "PHYS": 7, "BUS": 9, "ECON": 7, "ENGL": 7}
RANK_LOAD = {"Professor": 2, "Associate Professor": 3, "Assistant Professor": 3, "Lecturer": 4}
pid = 0
emp = 100000
for dcode, n in INSTR_PER_DEPT.items():
    for k in range(n):
        pid += 1
        emp += 1
        g = RNG.choice("FM")
        first = RNG.choice(FIRST_F if g == "F" else FIRST_M)
        last = RNG.choice(LAST)
        cc, city = random_place()
        rank = ["Professor", "Associate Professor", "Assistant Professor", "Lecturer"][
            0 if k == 0 else RNG.choices([0, 1, 2, 3], [2, 3, 3, 2])[0]]
        born = date(RNG.randint(1956, 1990), RNG.randint(1, 12), RNG.randint(1, 28))
        hired = date(max(born.year + 28, 1990) + RNG.randint(0, 8), RNG.choice([1, 8]), 15)
        hired = min(hired, date(2022, 8, 15))
        persons.append(dict(id=pid, first=first, last=last, dob=born, gender=g,
                            email=make_email(first, last, "northbridge.example.edu"), phone=phone(),
                            city=city, cc=cc, created=datetime(2022, 6, 1, 9, 0)))
        instructors.append(dict(id=pid, emp=f"E{emp}", dept=DEPT_ID[dcode], rank=rank, hired=hired,
                                office=f"{DEPT_BUILDING[DEPT_ID[dcode]].split()[0][:2].upper()}-{RNG.randint(100, 499)}",
                                load=RANK_LOAD[rank], effect=RNG.uniform(-2.0, 2.0)))
INSTR_BY_DEPT = defaultdict(list)
for ins in instructors:
    INSTR_BY_DEPT[ins["dept"]].append(ins)
CHAIRS = {d: next(i["id"] for i in INSTR_BY_DEPT[d] if i["rank"] == "Professor") for d in DEPT_ID.values()}

# --- registrar staff (persons that are neither students nor instructors: partial specialisation)
STAFF = []
for sid, (first, last) in zip((900, 901), (("Elena", "Petrova"), ("Marcus", "Reed"))):
    persons.append(dict(id=sid, first=first, last=last, dob=date(1984 if sid == 900 else 1991, 5, 17), gender="F" if sid == 900 else "M",
                        email=make_email(first, last, "registrar.northbridge.example.edu"), phone=phone(),
                        city="Boston", cc="US", created=datetime(2022, 6, 1, 9, 0)))
    STAFF.append(sid)

# --- student cohorts
COHORTS = {  # admit term idx -> {program_id: size}
    0: {1: 17, 2: 12, 3: 10, 4: 16, 5: 13},
    2: {1: 19, 2: 12, 3: 10, 4: 18, 5: 14, 6: 8, 7: 7},
    4: {1: 21, 2: 13, 3: 11, 4: 19, 5: 15, 6: 9, 7: 9},
    6: {1: 23, 2: 13, 3: 11, 4: 20, 5: 16, 6: 10, 7: 10},
    8: {1: 25, 2: 14, 3: 12, 4: 21, 5: 17, 6: 11, 7: 11},
}
next_student_pid = 1001
seq_by_year = defaultdict(int)
for tidx, plan in COHORTS.items():
    term = TERMS[tidx]
    for prog_id, size in plan.items():
        prog = PROG[prog_id]
        advisors = [i for i in INSTR_BY_DEPT[prog["dept"]] if i["rank"] != "Lecturer"]
        for _ in range(size):
            spid = next_student_pid
            next_student_pid += 1
            seq_by_year[term["year"]] += 1
            g = RNG.choice("FM")
            first = RNG.choice(FIRST_F if g == "F" else FIRST_M)
            last = RNG.choice(LAST)
            cc, city = random_place()
            age = RNG.randint(22, 29) if prog["grad"] else RNG.choice([17, 18, 18, 18, 19, 20])
            dob = date(term["year"] - age, RNG.randint(1, 12), RNG.randint(1, 28))
            persons.append(dict(id=spid, first=first, last=last, dob=dob, gender=RNG.choice([g] * 30 + ["X"]),
                                email=make_email(first, last, "students.northbridge.example.edu"), phone=phone(),
                                city=city, cc=cc,
                                created=datetime.combine(term["start"] - timedelta(days=RNG.randint(60, 150)), time(10, 0))))
            ability = RNG.gauss(0.45 if prog["grad"] else 0.0, 1.0)
            students[spid] = dict(
                id=spid, number=f"S{term['year']}{seq_by_year[term['year']]:04d}", program=prog_id, admit=tidx,
                advisor=RNG.choice(advisors)["id"], ability=ability, status="ACTIVE", final_status="ACTIVE",
                attempts=[],            # (term_idx, course_code, grade)
                terms_taken=0, last_standing=None, graduated_term=None, left_term=None,
                load_pref=RNG.choices([15, 16, 17, 18], [1, 3, 4, 4])[0] if not prog["grad"]
                else RNG.choices([9, 12], [3, 2])[0])

# =============================================================================
# 5. Academic rules mirrored from the database
# =============================================================================
def grade_ok_for(grade, min_grade):
    pts, passing, _, _ = GRADES[grade]
    if not passing:
        return False
    return pts is None or pts >= GRADES[min_grade][0]


def prereqs_ok(st, code, term_idx, in_progress=frozenset()):
    for pre, mg in COURSE[code]["prereqs"]:
        if pre in in_progress:
            continue
        if not any(c == pre and t < term_idx and grade_ok_for(g, mg) for t, c, g in st["attempts"]):
            return False
    return True


def passed_with_c_or_better(st, code):
    for _, c, g in st["attempts"]:
        if c != code:
            continue
        pts, passing, _, _ = GRADES[g]
        if passing and (pts is None or pts >= 2):
            return True
    return False


def earned(st, code, upto=None):
    return any(c == code and GRADES[g][3] and (upto is None or t <= upto) for t, c, g in st["attempts"])


def cumulative_gpa(st, upto):
    latest = {}
    for t, c, g in st["attempts"]:
        if t <= upto and GRADES[g][2]:
            if c not in latest or t > latest[c][0]:
                latest[c] = (t, g)
    if not latest:
        return None
    num = sum(GRADES[g][0] * COURSE[c]["credits"] for c, (t, g) in latest.items())
    den = sum(COURSE[c]["credits"] for c in latest)
    return r2(num / den)


def credits_earned(st, upto=None):
    codes = {c for t, c, g in st["attempts"] if GRADES[g][3] and (upto is None or t <= upto)}
    return sum((COURSE[c]["credits"] for c in codes), D(0))


def term_standing(st, tidx):
    rows = [(c, g) for t, c, g in st["attempts"] if t == tidx]
    if not rows:
        return None
    gpa_cr = sum((COURSE[c]["credits"] for c, g in rows if GRADES[g][2]), D(0))
    term_gpa = r2(sum(GRADES[g][0] * COURSE[c]["credits"] for c, g in rows if GRADES[g][2]) / gpa_cr) if gpa_cr else None
    cum = cumulative_gpa(st, tidx)
    prev = st["last_standing"]
    if cum is None or cum >= D("2.00"):
        s = "DEANS_LIST" if (term_gpa is not None and term_gpa >= D("3.50") and gpa_cr >= 12) else "GOOD"
    elif prev in ("PROBATION", "SUSPENSION"):
        s = "SUSPENSION"
    elif prev == "WARNING":
        s = "PROBATION"
    else:
        s = "WARNING"
    return s


def degree_audit_ok(st):
    prog = PROG[st["program"]]
    codes = {c for t, c, g in st["attempts"] if GRADES[g][3]}
    total = sum((COURSE[c]["credits"] for c in codes), D(0))
    upper = sum((COURSE[c]["credits"] for c in codes if COURSE[c]["level"] >= prog["upper_from"]), D(0))
    core_ok = all(c in codes for c in prog["core"])
    cg = cumulative_gpa(st, 99) or D(0)
    return total >= prog["credits"] and upper >= prog["min_upper"] and core_ok and cg >= prog["min_cgpa"]


# =============================================================================
# 6. Course choice
# =============================================================================
def allowed_level(st, prog):
    if prog["grad"]:
        return lambda lvl: lvl >= 500
    year = (st["terms_taken"] + 2) // 2          # 1st term -> year 1
    top = {1: 200, 2: 300, 3: 400, 4: 400}.get(year, 400)
    return lambda lvl: lvl <= top and lvl < 500


def wish_list(st, tidx, in_progress=frozenset(), exclude=frozenset()):
    """Ranked list of courses the student would like to take in term tidx."""
    prog = PROG[st["program"]]
    k = st["terms_taken"] + 1
    lvl_ok = allowed_level(st, prog)

    def eligible(code):
        pending = any(c == code and g == "I" for _, c, g in st["attempts"])   # incomplete: not retaken
        return (not pending and code not in exclude and code not in in_progress and lvl_ok(COURSE[code]["level"])
                and not passed_with_c_or_better(st, code) and not earned(st, code)
                and prereqs_ok(st, code, tidx, in_progress))

    ranked = []
    failed_core = [c for c in prog["core"] if any(cc == c and not GRADES[g][3] and g not in ("W", "I")
                                                   for _, cc, g in st["attempts"])]
    ranked += [c for c in failed_core if eligible(c)]
    ranked += [c for c, t in sorted(prog["core"].items(), key=lambda x: x[1]) if t <= k and eligible(c) and c not in ranked]
    ranked += [c for c, t in sorted(prog["core"].items(), key=lambda x: x[1]) if t == k + 1 and eligible(c) and c not in ranked]
    elec = [c for c in prog["electives"] if eligible(c) and c not in ranked]
    RNG.shuffle(elec)
    ranked += elec[:3]
    # free electives anywhere in the catalogue, weighted
    pool = []
    for code, c in COURSE.items():
        if code in ranked or code in prog["core"] or not eligible(code):
            continue
        w = 1.0
        if c["dept"] == prog["dept"]:
            w *= 3
        if c["level"] >= 300 and k >= 5 and not prog["grad"]:
            w *= 4
        if c["level"] == 100 and k >= 5:
            w *= 0.3
        if code in PASS_FAIL_COURSES:
            w *= 0.1
        pool.append((code, w))
    picks = []
    while pool and len(picks) < 8:
        total = sum(w for _, w in pool)
        x = RNG.uniform(0, total)
        for i, (code, w) in enumerate(pool):
            if x <= w:
                picks.append(code)
                pool.pop(i)
                break
            x -= w
        else:
            picks.append(pool.pop()[0])
    ranked += picks
    return ranked


def target_credits(st):
    prog = PROG[st["program"]]
    t = D(st["load_pref"])
    if st["last_standing"] in ("WARNING", "PROBATION"):
        t = min(t, D(13))
    if st["terms_taken"] == 0 and not prog["grad"]:
        t = max(t, D(15))
    return min(t, prog["max_term"])


# =============================================================================
# 7. Timetable resources
# =============================================================================
DAY_SLOTS = []
for h in (8, 9, 10, 11, 13, 14, 15):
    DAY_SLOTS.append(((1, 3, 5), time(h, 0), time(h, 50)))
for (h1, m1, h2, m2) in ((8, 0, 9, 15), (9, 30, 10, 45), (11, 0, 12, 15), (13, 0, 14, 15), (14, 30, 15, 45), (16, 0, 17, 15)):
    DAY_SLOTS.append(((2, 4), time(h1, m1), time(h2, m2)))
EVE_SLOTS = [((1, 3), time(18, 0), time(19, 15)), ((2, 4), time(18, 0), time(19, 15)),
             ((1, 3), time(19, 30), time(20, 45)), ((2, 4), time(19, 30), time(20, 45))]
SLOTS = DAY_SLOTS + EVE_SLOTS                 # slot index = position; all slots are pairwise disjoint
GRAD_SLOT_IDS = [6, 11, 12] + list(range(len(DAY_SLOTS), len(SLOTS)))   # late afternoon + evening
UG_SLOT_IDS = list(range(len(DAY_SLOTS)))

rooms = [dict(id=i + 1, building=b, number=n, cap=c, type=t) for i, (b, n, c, t) in enumerate(ROOMS)]

sections = []       # dicts
section_seq = 0
room_busy = set()   # (term, room, slot)
instr_busy = set()  # (term, instr, slot)
instr_load = defaultdict(int)  # (term, instr) -> sections


def cap_target(level):
    return {100: 40, 200: 36, 300: 30, 400: 26}.get(level, 22)


def open_sections(tidx, code, demand, spare=1.12):
    """Create enough sections for the demand; returns created sections."""
    global section_seq
    c = COURSE[code]
    target = cap_target(c["level"])
    n = max(1, math.ceil(demand * spare / target))
    per = max(8, math.ceil(demand * spare / n))
    created = []
    slot_ids = GRAD_SLOT_IDS[:] if c["level"] >= 500 else UG_SLOT_IDS[:]
    RNG.shuffle(slot_ids)
    used_slots = set()
    for k in range(n):
        placed = False
        for slot in slot_ids:
            if slot in used_slots:
                continue
            cands = [i for i in INSTR_BY_DEPT[c["dept"]]
                     if (tidx, i["id"], slot) not in instr_busy and instr_load[(tidx, i["id"])] < i["load"]]
            if not cands:
                continue
            cands.sort(key=lambda i: (instr_load[(tidx, i["id"])], RNG.random()))
            ins = cands[0]
            online = c["level"] >= 500 and RNG.random() < 0.15
            room = None
            if not online:
                rlist = sorted((r for r in rooms if r["cap"] >= per and (tidx, r["id"], slot) not in room_busy),
                               key=lambda r: (r["building"] != DEPT_BUILDING[c["dept"]], r["cap"]))
                if not rlist:
                    continue
                room = rlist[0]
            section_seq += 1
            sec = dict(id=section_seq, course=code, term=tidx, number=f"{k + 1:03d}", instr=ins["id"],
                       room=room["id"] if room else None, cap=min(per, room["cap"]) if room else per,
                       mode="ONLINE" if online else ("HYBRID" if c["level"] >= 500 and RNG.random() < 0.2 else "IN_PERSON"),
                       slot=slot, enrolled=[], status="OPEN", effect=ins["effect"])
            instr_busy.add((tidx, ins["id"], slot))
            instr_load[(tidx, ins["id"])] += 1
            if room:
                room_busy.add((tidx, room["id"], slot))
            used_slots.add(slot)
            sections.append(sec)
            created.append(sec)
            placed = True
            break
        if not placed:
            print(f"warning: could not place section {k + 1} of {code} in {TERMS[tidx]['code']}", file=sys.stderr)
    return created


# =============================================================================
# 8. Simulation
# =============================================================================
enrollments = []   # dicts
waitlist_rows = []


def rand_dt(d1: date, d2: date, h1=8, h2=20):
    days = max(0, (d2 - d1).days)
    d = d1 + timedelta(days=RNG.randint(0, days))
    return datetime.combine(d, time(RNG.randint(h1, h2 - 1), RNG.randint(0, 59), RNG.randint(0, 59)))


def score_for(st, code, sec):
    c = COURSE[code]
    base = 84.5 + 8 * st["ability"] + c["difficulty"] + sec["effect"] + RNG.gauss(0, 7.0)
    if c["level"] >= 500:
        base += 2
    return max(0.0, min(100.0, base))


def active_students(tidx):
    return [s for s in students.values()
            if s["admit"] <= tidx and s["status"] == "ACTIVE"]


def plan_and_assign(tidx, register_share=1.0, in_progress_map=None):
    """Collect wishes, open sections, place students. Returns {student_id: [sections]}."""
    in_progress_map = in_progress_map or {}
    roster = active_students(tidx)
    wishes = {}
    demand = defaultdict(int)
    for st in roster:
        w = wish_list(st, tidx, in_progress=in_progress_map.get(st["id"], frozenset()))
        wishes[st["id"]] = w
        tot, tgt = D(0), target_credits(st) + 6     # top choices plus two back-ups
        for code in w:
            if tot + COURSE[code]["credits"] > tgt:
                continue
            demand[code] += 1
            tot += COURSE[code]["credits"]
            if tot >= tgt - 1:
                break
    for code, dem in sorted(demand.items()):
        is_core = any(code in p["core"] for p in PROG.values())
        if dem >= 4 or (is_core and dem >= 1):
            open_sections(tidx, code, dem)

    by_course = defaultdict(list)
    for s in sections:
        if s["term"] == tidx:
            by_course[s["course"]].append(s)

    # seniority first (priority registration), random within the same seniority
    order = sorted(roster, key=lambda s: (-s["terms_taken"], RNG.random()))
    placed = {}
    for st in order:
        if register_share < 1.0 and RNG.random() > register_share:
            continue
        tgt = target_credits(st)
        tot, mine, slots = D(0), [], set()
        for code in wishes[st["id"]]:
            cr = COURSE[code]["credits"]
            if tot + cr > tgt:
                continue
            opts = sorted((s for s in by_course.get(code, []) if len(s["enrolled"]) < s["cap"] and s["slot"] not in slots),
                          key=lambda s: len(s["enrolled"]) / s["cap"])
            if not opts:
                continue
            sec = opts[0]
            sec["enrolled"].append(st["id"])
            mine.append(sec)
            slots.add(sec["slot"])
            tot += cr
            if tot >= tgt - 1:
                break
        placed[st["id"]] = mine
    return placed, wishes, by_course


def write_enrollment(st, sec, status, grade, tidx, basis="GRADED"):
    term = TERMS[tidx]
    enrolled_at = rand_dt(term["start"] - timedelta(days=95), term["start"] - timedelta(days=5))
    if status == "DROPPED":
        changed = rand_dt(max(enrolled_at.date(), term["start"] - timedelta(days=4)), term["add_drop"])
        posted = None
    elif status == "WITHDRAWN":
        posted = rand_dt(term["add_drop"] + timedelta(days=1), term["withdrawal"])
        changed = posted
    elif status == "COMPLETED":
        posted = datetime.combine(term["end"] + timedelta(days=RNG.randint(1, 5)), time(RNG.randint(9, 17), RNG.randint(0, 59)))
        changed = posted
    else:
        posted, changed = None, enrolled_at
    enrollments.append(dict(id=len(enrollments) + 1, student=st["id"], section=sec["id"], status=status,
                            basis=basis, enrolled_at=enrolled_at, changed=changed, grade=grade, posted=posted))
    return enrollments[-1]


award_calls = defaultdict(list)   # term idx -> [student ids]
stats = defaultdict(int)

for tidx in range(0, LAST_CLOSED + 1):
    placed, wishes, by_course = plan_and_assign(tidx)
    term_attempts = defaultdict(list)
    for sid, secs in placed.items():
        st = students[sid]
        for sec in secs:
            code = sec["course"]
            basis = "PASS_FAIL" if code in PASS_FAIL_COURSES else "GRADED"
            r = RNG.random()
            p_w = 0.02 + (0.05 if st["ability"] < -1.0 else 0)
            if r < 0.015:
                write_enrollment(st, sec, "DROPPED", None, tidx, basis)       # dropped in add/drop week
                sec["enrolled"].remove(sid)
                stats["dropped"] += 1
                continue
            if r < 0.015 + p_w:
                g = "W"
            elif r < 0.015 + p_w + 0.012 and tidx == LAST_CLOSED and st["ability"] > 0:
                g = "I"
            else:
                sc = score_for(st, code, sec)
                g = ("P" if sc >= 60 else "NP") if basis == "PASS_FAIL" else letter(sc)
            write_enrollment(st, sec, "WITHDRAWN" if g == "W" else "COMPLETED", g, tidx, basis)
            if g == "W":
                sec["enrolled"].remove(sid)   # a withdrawn student no longer occupies a seat
            term_attempts[sid].append((tidx, code, g))
            stats[f"grade_{g}"] += 1
    # end of term: standing, suspension, graduation, drop-outs
    for sid, rows in term_attempts.items():
        st = students[sid]
        st["attempts"].extend(rows)
    for st in active_students(tidx):
        if not any(t == tidx for t, _, _ in st["attempts"]):
            continue                                # nothing on the record this term
        s = term_standing(st, tidx)
        st["last_standing"] = s
        if s == "SUSPENSION":
            st["status"] = "SUSPENDED"              # the database sets it in sp_close_term
            stats["suspended"] += 1
            continue
        st["terms_taken"] += 1
        prog = PROG[st["program"]]
        if st["terms_taken"] >= prog["duration"] - 1 and degree_audit_ok(st):
            st["status"] = "GRADUATED"
            st["final_status"] = "ACTIVE"          # the database sets GRADUATED in sp_award_degree
            st["graduated_term"] = tidx
            award_calls[tidx].append(st["id"])
            stats["graduated"] += 1
            continue
        p_leave = 0.012 + (0.06 if st["last_standing"] in ("WARNING", "PROBATION") else 0)
        if RNG.random() < p_leave:
            st["status"] = "LEFT"
            st["final_status"] = "WITHDRAWN"
            st["left_term"] = tidx
            stats["left"] += 1

# --- current term (2026FA): in progress, no final grades yet
placed_cur, _, _ = plan_and_assign(CURRENT)
current_enr = []
in_progress = defaultdict(set)
for sid, secs in placed_cur.items():
    st = students[sid]
    for sec in secs:
        code = sec["course"]
        basis = "PASS_FAIL" if code in PASS_FAIL_COURSES else "GRADED"
        if RNG.random() < 0.02:
            write_enrollment(st, sec, "DROPPED", None, CURRENT, basis)
            sec["enrolled"].remove(sid)
            continue
        e = write_enrollment(st, sec, "ENROLLED", None, CURRENT, basis)
        current_enr.append((e, st, sec))
        in_progress[sid].add(code)
for st in students.values():
    if placed_cur.get(st["id"]):
        st["terms_taken"] += 1

# --- next term (2027SP): registration open, ~70 % of students registered so far
placed_next, wishes_next, by_course_next = plan_and_assign(NEXT, register_share=0.70,
                                                           in_progress_map={k: frozenset(v) for k, v in in_progress.items()})
registered_next = set()
for sid, secs in placed_next.items():
    for sec in secs:
        write_enrollment(students[sid], sec, "ENROLLED", None, NEXT,
                         "PASS_FAIL" if sec["course"] in PASS_FAIL_COURSES else "GRADED")
        registered_next.add(sid)
for e in enrollments:
    if e["status"] == "ENROLLED" and sections[e["section"] - 1]["term"] == NEXT:
        e["enrolled_at"] = rand_dt(date(2026, 11, 2), date(2026, 12, 11))
        e["changed"] = e["enrolled_at"]

# make two popular sections full and give them a waiting list
next_secs = [s for s in sections if s["term"] == NEXT and len(s["enrolled"]) >= 15]
next_secs.sort(key=lambda s: -len(s["enrolled"]))
for sec in next_secs[:4]:
    sec["cap"] = len(sec["enrolled"])          # section now exactly full
    queue = []
    for sid in registered_next:
        st = students[sid]
        if sid in sec["enrolled"] or len(queue) >= 5:
            continue
        mine = [s for s in sections if s["term"] == NEXT and sid in s["enrolled"]]
        if any(s["course"] == sec["course"] for s in mine) or any(s["slot"] == sec["slot"] for s in mine):
            continue
        load = sum((COURSE[s["course"]]["credits"] for s in mine), D(0))
        prog = PROG[st["program"]]
        if load + COURSE[sec["course"]]["credits"] > prog["max_term"]:
            continue
        if sec["course"] not in wish_list(st, NEXT, in_progress=frozenset(in_progress.get(sid, set())),
                                          exclude=frozenset(s["course"] for s in mine)):
            continue
        queue.append(sid)
    for k, sid in enumerate(queue):
        waitlist_rows.append(dict(student=sid, section=sec["id"],
                                  at=datetime(2026, 11, 20, 9, 0) + timedelta(hours=7 * k, minutes=RNG.randint(0, 59))))

# sections nobody ended up taking in finished/running terms were cancelled
for sec in sections:
    if sec["term"] <= CURRENT and not sec["enrolled"]:
        sec["status"] = "CANCELLED"
        stats["cancelled_sections"] += 1

# =============================================================================
# 9. Holds, assessments, demo accounts
# =============================================================================
holds = []
active_now = [s for s in students.values() if s["status"] == "ACTIVE"]
unregistered = [s for s in active_now if s["id"] not in registered_next]
for st in RNG.sample(unregistered, min(10, len(unregistered))):
    htype = RNG.choice(["FINANCIAL", "FINANCIAL", "ADVISING", "LIBRARY", "MEDICAL"])
    reason = {"FINANCIAL": "Outstanding tuition balance for Fall 2026",
              "ADVISING": "Mandatory advising meeting not completed",
              "LIBRARY": "Overdue library materials",
              "MEDICAL": "Immunisation record missing"}[htype]
    holds.append(dict(student=st["id"], type=htype, reason=reason, placed=date(2026, 11, RNG.randint(10, 30)), released=None))
for st in RNG.sample(list(students.values()), 25):
    t = TERMS[RNG.randint(st["admit"], CURRENT)]
    placed_on = t["start"] + timedelta(days=RNG.randint(-40, 60))
    if placed_on >= date(2026, 11, 1):
        continue
    holds.append(dict(student=st["id"], type=RNG.choice(["FINANCIAL", "ADVISING", "LIBRARY", "DISCIPLINARY"]),
                      reason="Resolved administrative hold", placed=placed_on,
                      released=placed_on + timedelta(days=RNG.randint(2, 30))))

assessments, scores = [], []
ASSESS_TEMPLATE = [("Assignments", "ASSIGNMENT", D(20), 40, 59), ("Midterm Exam", "MIDTERM", D(30), 46, 45),
                   ("Term Project", "PROJECT", D(15), 81, 30), ("Final Exam", "FINAL_EXAM", D(35), 105, 0)]
cur_secs = [s for s in sections if s["term"] == CURRENT]
for sec in cur_secs:
    term = TERMS[CURRENT]
    project_graded = RNG.random() < 0.7
    for title, atype, w, due_off, graded_off in ASSESS_TEMPLATE:
        aid = len(assessments) + 1
        mx = D(100) if atype != "ASSIGNMENT" else D(50)
        assessments.append(dict(id=aid, section=sec["id"], title=title, type=atype, weight=w, max=mx,
                                due=term["start"] + timedelta(days=due_off)))
        if atype == "FINAL_EXAM" or (atype == "PROJECT" and not project_graded):
            continue
        for e, st, s2 in current_enr:
            if s2["id"] != sec["id"]:
                continue
            pct = score_for(st, sec["course"], sec)
            val = (D(str(round(pct, 1))) * mx / 100).quantize(D("0.5"))
            scores.append(dict(assessment=aid, enrollment=e["id"], score=min(val, mx),
                               at=datetime.combine(term["start"] + timedelta(days=due_off + 9), time(16, 0))))

# demo accounts: an instructor teaching now, a regular student who can still register
teaching_now = defaultdict(int)
for sec in cur_secs:
    teaching_now[sec["instr"]] += len(sec["enrolled"])
demo_instructor = max((i for i in instructors if i["dept"] == DEPT_ID["CS"]), key=lambda i: teaching_now[i["id"]])["id"]
demo_student = None
for st in sorted(students.values(), key=lambda s: s["id"]):
    if (st["program"] == 1 and st["admit"] == 4 and st["status"] == "ACTIVE" and st["id"] in registered_next
            and st["id"] in in_progress and not any(h["student"] == st["id"] and h["released"] is None for h in holds)
            and len(in_progress[st["id"]]) >= 4 and st["last_standing"] in ("GOOD", "DEANS_LIST")):
        demo_student = st["id"]
        break
assert demo_student, "no demo student found"

# =============================================================================
# 10. SQL output
# =============================================================================
def q(v):
    if v is None:
        return "NULL"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, Decimal)):
        return str(v)
    if isinstance(v, float):
        return repr(v)
    if isinstance(v, datetime):
        return "'" + v.strftime("%Y-%m-%d %H:%M:%S") + "+00'"
    if isinstance(v, date):
        return "'" + v.isoformat() + "'"
    if isinstance(v, time):
        return "'" + v.strftime("%H:%M") + "'"
    return "'" + str(v).replace("'", "''") + "'"


out = []
w = out.append


def insert(table, cols, rows, batch=400):
    if not rows:
        return
    w(f"\n-- {table}: {len(rows)} rows")
    for i in range(0, len(rows), batch):
        chunk = rows[i:i + batch]
        w(f"INSERT INTO {table} ({', '.join(cols)}) VALUES")
        w(",\n".join("  (" + ", ".join(q(v) for v in r) + ")" for r in chunk) + ";")


w("-- =============================================================================")
w("--  Student Enrollment and Academic Records Database")
w("--  File 09 - Sample data (GENERATED by scripts/generate_data.py - do not edit)")
w("--  Fictional institution: Northbridge University. All people are fictitious.")
w("--  Simulated period: Fall 2022 (first cohort) .. Spring 2027 (registration open)")
w("-- =============================================================================")
w("\\set ON_ERROR_STOP on")
w("SET search_path TO academic, public;")
w("SET client_min_messages = warning;")
w("BEGIN;")

insert("department", ["dept_id", "dept_code", "dept_name", "faculty_name", "building", "phone", "established_year"],
       [d for d in DEPTS])
insert("person", ["person_id", "first_name", "last_name", "date_of_birth", "gender", "email", "phone", "city",
                  "country_code", "created_at", "updated_at"],
       [(p["id"], p["first"], p["last"], p["dob"], p["gender"], p["email"], p["phone"], p["city"], p["cc"],
         p["created"], p["created"]) for p in sorted(persons, key=lambda p: p["id"])])
insert("instructor", ["instructor_id", "employee_number", "dept_id", "academic_rank", "hire_date", "office", "is_active"],
       [(i["id"], i["emp"], i["dept"], i["rank"], i["hired"], i["office"], True) for i in instructors])
w("")
for d, c in CHAIRS.items():
    w(f"UPDATE department SET chair_id = {c} WHERE dept_id = {d};")
insert("program", ["program_id", "program_code", "program_name", "degree_level", "dept_id", "total_credits_required",
                   "upper_level_from", "min_upper_level_credits", "min_cgpa", "max_credits_per_term", "duration_terms"],
       [(p["id"], p["code"], p["name"], p["level"], p["dept"], p["credits"], p["upper_from"], p["min_upper"],
         p["min_cgpa"], p["max_term"], p["duration"]) for p in PROG.values()])
insert("course", ["course_id", "course_code", "title", "description", "dept_id", "credits"],
       [(c["id"], c["code"], c["title"], DESCRIPTIONS.get(c["code"]), c["dept"], c["credits"]) for c in COURSE.values()])
insert("course_prerequisite", ["course_id", "prereq_course_id", "min_grade"],
       [(c["id"], COURSE[p]["id"], mg) for c in COURSE.values() for p, mg in c["prereqs"]])
insert("program_course", ["program_id", "course_id", "requirement_type", "recommended_term"],
       [(p["id"], COURSE[c]["id"], "CORE", t) for p in PROG.values() for c, t in p["core"].items()] +
       [(p["id"], COURSE[c]["id"], "ELECTIVE", None) for p in PROG.values() for c in p["electives"]])
insert("academic_term", ["term_id", "term_year", "season", "start_date", "end_date", "add_drop_deadline",
                         "withdrawal_deadline", "term_status"],
       [(t["id"], t["year"], t["season"], t["start"], t["end"], t["add_drop"], t["withdrawal"], t["status"]) for t in TERMS])
insert("classroom", ["room_id", "building", "room_number", "capacity", "room_type"],
       [(r["id"], r["building"], r["number"], r["cap"], r["type"]) for r in rooms])
insert("student", ["student_id", "student_number", "program_id", "admit_term_id", "advisor_id", "student_status"],
       [(s["id"], s["number"], s["program"], s["admit"] + 1, s["advisor"], s["final_status"]) for s in students.values()])
insert("user_account", ["db_username", "person_id", "created_at"],
       [("demo_registrar", 900, datetime(2022, 6, 1, 9, 0)), ("demo_instructor", demo_instructor, datetime(2022, 6, 1, 9, 0)),
        ("demo_student", demo_student, datetime(2024, 8, 1, 9, 0))])
insert("student_hold", ["student_id", "hold_type", "reason", "placed_on", "released_on"],
       [(h["student"], h["type"], h["reason"], h["placed"], h["released"]) for h in holds])
insert("course_section", ["section_id", "course_id", "term_id", "section_number", "instructor_id", "room_id", "capacity",
                          "delivery_mode", "section_status"],
       [(s["id"], COURSE[s["course"]]["id"], s["term"] + 1, s["number"], s["instr"], s["room"], s["cap"], s["mode"],
         s["status"]) for s in sections])
insert("section_meeting", ["section_id", "day_of_week", "start_time", "end_time", "meeting_type"],
       [(s["id"], d, SLOTS[s["slot"]][1], SLOTS[s["slot"]][2], "LECTURE") for s in sections for d in SLOTS[s["slot"]][0]])
insert("enrollment", ["enrollment_id", "student_id", "section_id", "enrollment_status", "grading_basis", "enrolled_at",
                      "status_changed_at", "grade_code", "grade_posted_at"],
       [(e["id"], e["student"], e["section"], e["status"], e["basis"], e["enrolled_at"], e["changed"], e["grade"],
         e["posted"]) for e in enrollments], batch=500)
insert("waitlist", ["student_id", "section_id", "requested_at"],
       [(x["student"], x["section"], x["at"]) for x in waitlist_rows])
insert("assessment", ["assessment_id", "section_id", "title", "assessment_type", "weight_percent", "max_score", "due_date"],
       [(a["id"], a["section"], a["title"], a["type"], a["weight"], a["max"], a["due"]) for a in assessments])
insert("assessment_score", ["assessment_id", "enrollment_id", "score", "graded_at"],
       [(s["assessment"], s["enrollment"], s["score"], s["at"]) for s in scores], batch=500)

w("\n-- keep identity sequences ahead of the explicit keys used above")
w("DO $$\nBEGIN")
for table, col in [("department", "dept_id"), ("person", "person_id"), ("program", "program_id"), ("course", "course_id"),
                   ("academic_term", "term_id"), ("classroom", "room_id"), ("student_hold", "hold_id"),
                   ("course_section", "section_id"), ("enrollment", "enrollment_id"), ("assessment", "assessment_id")]:
    w(f"    PERFORM setval(pg_get_serial_sequence('academic.{table}', '{col}'), (SELECT max({col}) FROM {table}));")
w("END;\n$$;")
w("COMMIT;")

w("\n-- -----------------------------------------------------------------------------")
w("-- Replay the academic history through the real procedures: close every past")
w("-- term (writes term_standing, suspends students) and confer degrees.")
w("-- -----------------------------------------------------------------------------")
for tidx in range(0, LAST_CLOSED + 1):
    w(f"CALL sp_close_term({tidx + 1}::smallint);")
    for sid in award_calls.get(tidx, []):
        w(f"CALL sp_award_degree({sid}, {tidx + 1}::smallint);")

# resolve a few incompletes from the last closed term (audited grade changes)
incompletes = [e for e in enrollments if e["grade"] == "I"]
if incompletes:
    w("\n-- Incomplete grades resolved after the term was closed (creates grade_audit rows)")
    w("BEGIN;")
    w("SET LOCAL app.grade_change_reason = 'Incomplete resolved: outstanding coursework submitted';")
    for e in incompletes[:3]:
        sec = sections[e["section"] - 1]
        g = letter(score_for(students[e["student"]], sec["course"], sec))
        w(f"UPDATE enrollment SET grade_code = '{g}' WHERE enrollment_id = {e['id']};")
    w("COMMIT;")

w("\nANALYZE;")
OUT.write_text("\n".join(out) + "\n")

# ----------------------------------------------------------------------------- summary
print(f"written {OUT}", file=sys.stderr)
print(f"persons={len(persons)} instructors={len(instructors)} students={len(students)} sections={len(sections)} "
      f"enrollments={len(enrollments)} waitlist={len(waitlist_rows)} assessments={len(assessments)} "
      f"scores={len(scores)} holds={len(holds)}", file=sys.stderr)
print(dict(stats), file=sys.stderr)
print(f"demo_student={demo_student} demo_instructor={demo_instructor}", file=sys.stderr)
for tidx in range(len(TERMS)):
    n = sum(1 for s in sections if s["term"] == tidx)
    print(f"  {TERMS[tidx]['code']}: sections={n}", file=sys.stderr)
