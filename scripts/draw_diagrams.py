#!/usr/bin/env python3
"""
Draw the project diagrams as standalone SVG files (no external libraries):

  docs/diagrams/er_conceptual.svg  - conceptual ER diagram, Chen notation
                                     (weak entity, identifying relationship,
                                      ISA hierarchy, associative entities)
  docs/diagrams/er_logical.svg     - logical relational schema, crow's-foot
                                     notation, every table/column/PK/FK

Usage: python3 scripts/draw_diagrams.py
"""
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "docs" / "diagrams"
OUT.mkdir(parents=True, exist_ok=True)

INK = "#1f2933"
MUTED = "#52606d"
ENT_FILL = "#e8f1fb"
ENT_STROKE = "#2f6fb2"
REL_FILL = "#fdf3e1"
REL_STROKE = "#c07a12"
ASSOC_FILL = "#eaf6ec"
ASSOC_STROKE = "#2f8a48"
FONT = "Helvetica, Arial, 'DejaVu Sans', sans-serif"
MONO = "'DejaVu Sans Mono', Menlo, Consolas, monospace"


def text_w(s, size=12):
    return len(s) * size * 0.6


# =============================================================================
# 1. Conceptual ER diagram (Chen notation)
# =============================================================================
class Shape:
    def __init__(self, kind, name, x, y, key=None, w=None, h=None):
        self.kind, self.name, self.x, self.y, self.key = kind, name, x, y, key
        if kind in ("entity", "weak", "assoc"):
            self.w = w or max(150, text_w(name, 13) + 34)
            self.h = h or (52 if key else 40)
        elif kind in ("rel", "idrel"):
            self.w = w or max(118, text_w(name, 11) + 50)
            self.h = h or 58
        elif kind == "isa":
            self.w, self.h = 64, 52

    def anchor(self, side, off=0):
        x, y, w, h = self.x, self.y, self.w, self.h
        return {"top": (x + off, y - h / 2), "bottom": (x + off, y + h / 2),
                "left": (x - w / 2, y + off), "right": (x + w / 2, y + off)}[side]


def chen():
    dx = 140
    S = {}

    def ent(name, x, y, key=None, kind="entity"):
        S[name] = Shape(kind, name, x + dx, y, key)

    def rel(name, x, y, kind="rel"):
        S[name] = Shape(kind, name, x + dx, y)

    ent("PROGRAM", 130, 110, "program_id")
    rel("HOSTS", 300, 110)
    ent("DEPARTMENT", 480, 110, "dept_id")
    rel("OFFERS", 655, 110)
    ent("COURSE", 830, 110, "course_id")
    rel("REQUIRES", 1060, 110)
    rel("CURRICULUM", 480, 34)
    rel("WORKS_IN", 410, 255)
    rel("CHAIRS", 550, 255)
    ent("INSTRUCTOR", 480, 400, "instructor_id")
    rel("TEACHES", 655, 400)
    ent("COURSE_SECTION", 860, 400, "section_id")
    rel("OFFERED_AS", 830, 255)
    rel("HAS_MEETING", 1060, 262, "idrel")
    ent("SECTION_MEETING", 1270, 190, "day, start_time", "weak")
    rel("HELD_IN", 1100, 345)
    ent("CLASSROOM", 1330, 310, "room_id")
    rel("SCHEDULED_IN", 1100, 440)
    ent("ACADEMIC_TERM", 1330, 455, "term_id")
    ent("USER_ACCOUNT", 130, 330, "db_username")
    rel("HAS_ACCOUNT", 130, 455)
    ent("PERSON", 130, 580, "person_id")
    S["ISA"] = Shape("isa", "ISA", 300 + dx, 580)
    rel("ADVISES", 480, 580)
    ent("STUDENT", 480, 760, "student_id")
    rel("HAS_HOLD", 300, 760)
    ent("STUDENT_HOLD", 120, 760, "hold_id")
    rel("WAITS_FOR", 665, 580)
    ent("ENROLLMENT", 860, 760, "enrollment_id", "assoc")
    rel("GRADED_WITH", 1060, 760)
    ent("GRADE_SCALE", 1290, 760, "grade_code")
    rel("HAS_ASSESSMENT", 1060, 530)
    ent("ASSESSMENT", 1290, 600, "assessment_id")
    rel("SCORED", 1080, 660)
    ent("TERM_STANDING", 860, 905, "student_id, term_id", "assoc")
    ent("DEGREE_AWARD", 300, 905, "award_id", "assoc")
    rel("MAJORS_IN", -25, 455)

    lines = []   # (points, card_a, card_b, label)

    def link(a, aside, b, bside, ca="", cb="", aoff=0, boff=0, via=(), label=None, double=False):
        p1 = S[a].anchor(aside, aoff)
        p2 = S[b].anchor(bside, boff)
        pts = [p1] + [(x + dx if x is not None else None, y) for x, y in via] + [p2]
        lines.append((pts, ca, cb, label, double))

    link("PROGRAM", "right", "HOSTS", "left", "N")
    link("HOSTS", "right", "DEPARTMENT", "left", "", "1")
    link("DEPARTMENT", "right", "OFFERS", "left", "1")
    link("OFFERS", "right", "COURSE", "left", "", "N")
    link("PROGRAM", "top", "CURRICULUM", "left", "M", via=[(130, 34)])
    link("CURRICULUM", "right", "COURSE", "top", "", "N", via=[(830, 34)])
    link("COURSE", "right", "REQUIRES", "left", "M", "", label="requires")
    link("COURSE", "bottom", "REQUIRES", "bottom", "N", "", aoff=45, via=[(875, 165), (1060, 165)], label="is required by")
    link("DEPARTMENT", "bottom", "WORKS_IN", "top", "1", aoff=-40, via=[(440, 175), (410, 175)])
    link("WORKS_IN", "bottom", "INSTRUCTOR", "top", "", "N", boff=-40, via=[(410, 335), (440, 335)])
    link("DEPARTMENT", "bottom", "CHAIRS", "top", "0..1", aoff=40, via=[(520, 175), (550, 175)])
    link("CHAIRS", "bottom", "INSTRUCTOR", "top", "", "1", boff=40, via=[(550, 335), (520, 335)])
    link("INSTRUCTOR", "right", "TEACHES", "left", "1")
    link("TEACHES", "right", "COURSE_SECTION", "left", "", "N")
    link("COURSE", "bottom", "OFFERED_AS", "top", "1")
    link("OFFERED_AS", "bottom", "COURSE_SECTION", "top", "", "N", boff=-30, via=[(830, 360)])
    link("COURSE_SECTION", "top", "HAS_MEETING", "left", "1", aoff=40, via=[(900, 262)], double=False)
    link("HAS_MEETING", "right", "SECTION_MEETING", "bottom", "", "N", via=[(1270, 262)], double=True)
    link("COURSE_SECTION", "right", "HELD_IN", "left", "N", aoff=-12, via=[(1010, 388), (1010, 345)])
    link("HELD_IN", "right", "CLASSROOM", "left", "", "1", via=[(1230, 345), (1230, 310)])
    link("COURSE_SECTION", "right", "SCHEDULED_IN", "left", "N", aoff=12, via=[(1010, 412), (1010, 440)])
    link("SCHEDULED_IN", "right", "ACADEMIC_TERM", "left", "", "1", via=[(1230, 440), (1230, 455)])
    link("USER_ACCOUNT", "bottom", "HAS_ACCOUNT", "top", "0..1")
    link("HAS_ACCOUNT", "bottom", "PERSON", "top", "", "1")
    link("PERSON", "right", "ISA", "left")
    link("ISA", "right", "INSTRUCTOR", "left", via=[(375, 580), (375, 400)])
    link("ISA", "right", "STUDENT", "top", boff=-45, via=[(375, 580), (375, 690), (435, 690)])
    link("INSTRUCTOR", "bottom", "ADVISES", "top", "1")
    link("ADVISES", "bottom", "STUDENT", "top", "", "N")
    link("STUDENT", "left", "HAS_HOLD", "right", "1")
    link("HAS_HOLD", "left", "STUDENT_HOLD", "right", "", "N")
    link("STUDENT", "right", "WAITS_FOR", "bottom", "M", aoff=-14, via=[(665, 746)])
    link("WAITS_FOR", "top", "COURSE_SECTION", "bottom", "", "N", boff=-50, via=[(665, 480), (810, 480)])
    link("STUDENT", "right", "ENROLLMENT", "left", "1", "N", aoff=10, boff=10)
    link("ENROLLMENT", "top", "COURSE_SECTION", "bottom", "N", "1", aoff=0, boff=0)
    link("ENROLLMENT", "right", "GRADED_WITH", "left", "N")
    link("GRADED_WITH", "right", "GRADE_SCALE", "left", "", "1")
    link("COURSE_SECTION", "bottom", "HAS_ASSESSMENT", "left", "1", aoff=50, via=[(910, 530)])
    link("HAS_ASSESSMENT", "right", "ASSESSMENT", "top", "", "N", via=[(1290, 530)])
    link("ASSESSMENT", "left", "SCORED", "right", "M", aoff=12, via=[(1180, 612), (1180, 660)])
    link("SCORED", "left", "ENROLLMENT", "top", "", "N", boff=45, via=[(905, 660)])
    link("STUDENT", "bottom", "TERM_STANDING", "left", "1", "N", aoff=40, via=[(520, 905)])
    link("TERM_STANDING", "right", "ACADEMIC_TERM", "bottom", "N", "1", boff=40, via=[(1440, 905), (1440, 505), (1370, 505)])
    link("STUDENT", "bottom", "DEGREE_AWARD", "right", "1", "N", aoff=-20, via=[(460, 905)])
    link("DEGREE_AWARD", "bottom", "ACADEMIC_TERM", "right", "N", "1", via=[(300, 975), (1470, 975), (1470, 455)])
    link("DEGREE_AWARD", "left", "PROGRAM", "left", "N", "1", via=[(-100, 905), (-100, 110)])
    link("STUDENT", "bottom", "MAJORS_IN", "bottom", "N", aoff=-50, via=[(430, 840), (-25, 840)])
    link("MAJORS_IN", "top", "PROGRAM", "bottom", "", "1", boff=-40, via=[(-25, 180), (90, 180)])

    W, H = 1710, 1010
    o = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" '
         f'font-family="{FONT}">',
         f'<rect width="{W}" height="{H}" fill="#ffffff"/>']
    # connectors first (shapes are painted on top)
    for pts, ca, cb, label, double in lines:
        d = " ".join(f"{x:.1f},{y:.1f}" for x, y in pts)
        if double:
            o.append(f'<polyline points="{d}" fill="none" stroke="{INK}" stroke-width="5"/>')
            o.append(f'<polyline points="{d}" fill="none" stroke="#ffffff" stroke-width="2"/>')
        else:
            o.append(f'<polyline points="{d}" fill="none" stroke="{INK}" stroke-width="1.4"/>')

        def card(p, q, txt):
            if not txt:
                return
            x, y = p
            ux, uy = q[0] - p[0], q[1] - p[1]
            n = max((ux * ux + uy * uy) ** 0.5, 1)
            ux, uy = ux / n, uy / n
            tx, ty = x + ux * 14 - uy * 9, y + uy * 14 + ux * 9 + 4
            o.append(f'<text x="{tx:.1f}" y="{ty:.1f}" font-size="13" font-weight="700" fill="#b42318" '
                     f'stroke="#ffffff" stroke-width="3" paint-order="stroke" '
                     f'text-anchor="middle">{escape(txt)}</text>')
        card(pts[0], pts[1], ca)
        card(pts[-1], pts[-2], cb)
        if label:
            a, b = (pts[1], pts[2]) if len(pts) > 2 else (pts[0], pts[1])
            mx, my = (a[0] + b[0]) / 2, min(a[1], b[1]) - 6
            o.append(f'<text x="{mx:.1f}" y="{my:.1f}" font-size="10" font-style="italic" fill="{MUTED}" '
                     f'text-anchor="middle">{escape(label)}</text>')

    for s in S.values():
        x, y, w, h = s.x, s.y, s.w, s.h
        if s.kind in ("entity", "weak", "assoc"):
            fill, stroke = (ASSOC_FILL, ASSOC_STROKE) if s.kind == "assoc" else (ENT_FILL, ENT_STROKE)
            o.append(f'<rect x="{x - w / 2:.1f}" y="{y - h / 2:.1f}" width="{w:.1f}" height="{h:.1f}" '
                     f'fill="{fill}" stroke="{stroke}" stroke-width="1.8"/>')
            if s.kind == "weak":
                o.append(f'<rect x="{x - w / 2 + 4:.1f}" y="{y - h / 2 + 4:.1f}" width="{w - 8:.1f}" height="{h - 8:.1f}" '
                         f'fill="none" stroke="{stroke}" stroke-width="1.4"/>')
            if s.kind == "assoc":
                o.append(f'<polygon points="{x - w / 2 + 6:.1f},{y:.1f} {x:.1f},{y - h / 2 + 4:.1f} '
                         f'{x + w / 2 - 6:.1f},{y:.1f} {x:.1f},{y + h / 2 - 4:.1f}" fill="#ffffff" fill-opacity="0.65" '
                         f'stroke="{stroke}" stroke-width="1.1"/>')
            ty = y - 3 if s.key else y + 5
            o.append(f'<text x="{x:.1f}" y="{ty:.1f}" font-size="13" font-weight="700" fill="{INK}" '
                     f'stroke="{fill}" stroke-width="4" paint-order="stroke" '
                     f'text-anchor="middle">{escape(s.name)}</text>')
            if s.key:
                o.append(f'<text x="{x:.1f}" y="{y + 14:.1f}" font-size="10.5" fill="{MUTED}" text-anchor="middle" '
                     f'stroke="{fill}" stroke-width="3" paint-order="stroke" '
                         f'text-decoration="underline" style="text-decoration:underline">{escape(s.key)}</text>')
        elif s.kind in ("rel", "idrel"):
            pts = f"{x - w / 2:.1f},{y:.1f} {x:.1f},{y - h / 2:.1f} {x + w / 2:.1f},{y:.1f} {x:.1f},{y + h / 2:.1f}"
            o.append(f'<polygon points="{pts}" fill="{REL_FILL}" stroke="{REL_STROKE}" stroke-width="1.8"/>')
            if s.kind == "idrel":
                pts2 = f"{x - w / 2 + 9:.1f},{y:.1f} {x:.1f},{y - h / 2 + 5:.1f} {x + w / 2 - 9:.1f},{y:.1f} {x:.1f},{y + h / 2 - 5:.1f}"
                o.append(f'<polygon points="{pts2}" fill="none" stroke="{REL_STROKE}" stroke-width="1.3"/>')
            o.append(f'<text x="{x:.1f}" y="{y + 4:.1f}" font-size="10.5" font-weight="700" fill="{INK}" '
                     f'text-anchor="middle">{escape(s.name)}</text>')
        elif s.kind == "isa":
            pts = f"{x - w / 2:.1f},{y:.1f} {x + w / 2:.1f},{y - h / 2:.1f} {x + w / 2:.1f},{y + h / 2:.1f}"
            o.append(f'<polygon points="{pts}" fill="#f4ecfb" stroke="#7a3fb0" stroke-width="1.8"/>')
            o.append(f'<text x="{x + 8:.1f}" y="{y + 4:.1f}" font-size="11" font-weight="700" fill="{INK}" '
                     f'text-anchor="middle">ISA</text>')
            o.append(f'<text x="{x + 8:.1f}" y="{y + 40:.1f}" font-size="10" fill="#7a3fb0" '
                     f'text-anchor="middle">(o, partial)</text>')

    # legend
    lx, ly = W - 445, 40
    o.append(f'<rect x="{lx}" y="{ly - 22}" width="430" height="92" fill="#ffffff" stroke="#cbd2d9"/>')
    o.append(f'<text x="{lx + 10}" y="{ly - 4}" font-size="11" font-weight="700" fill="{INK}">Legend (Chen notation)</text>')
    items = [("rect", ENT_FILL, ENT_STROKE, "Entity (key underlined)"), ("weak", ENT_FILL, ENT_STROKE, "Weak entity"),
             ("diamond", REL_FILL, REL_STROKE, "Relationship"), ("ddiamond", REL_FILL, REL_STROKE, "Identifying rel."),
             ("assoc", ASSOC_FILL, ASSOC_STROKE, "Associative entity (M:N + attributes)"), ("card", None, None, "1 / N / M cardinality")]
    for i, (kind, fill, stroke, label) in enumerate(items):
        cx = lx + 18 + (i % 2) * 245
        cy = ly + 12 + (i // 2) * 20
        if kind in ("rect", "weak", "assoc"):
            o.append(f'<rect x="{cx - 10}" y="{cy - 7}" width="22" height="14" fill="{fill}" stroke="{stroke}"/>')
            if kind == "weak":
                o.append(f'<rect x="{cx - 7}" y="{cy - 4}" width="16" height="8" fill="none" stroke="{stroke}"/>')
            if kind == "assoc":
                o.append(f'<polygon points="{cx - 8},{cy} {cx + 1},{cy - 6} {cx + 10},{cy} {cx + 1},{cy + 6}" fill="none" stroke="{stroke}"/>')
        elif kind in ("diamond", "ddiamond"):
            o.append(f'<polygon points="{cx - 11},{cy} {cx + 1},{cy - 8} {cx + 13},{cy} {cx + 1},{cy + 8}" fill="{fill}" stroke="{stroke}"/>')
            if kind == "ddiamond":
                o.append(f'<polygon points="{cx - 6},{cy} {cx + 1},{cy - 4} {cx + 8},{cy} {cx + 1},{cy + 4}" fill="none" stroke="{stroke}"/>')
        else:
            o.append(f'<text x="{cx}" y="{cy + 4}" font-size="12" font-weight="700" fill="#b42318" text-anchor="middle">N</text>')
        o.append(f'<text x="{cx + 20}" y="{cy + 4}" font-size="11" fill="{INK}">{escape(label)}</text>')
    o.append(f'<text x="{40}" y="{H - 10}" font-size="11" fill="{MUTED}">Figure 1 - Conceptual model of the Student '
             f'Enrollment and Academic Records database. ISA: overlapping (o), partial specialisation of PERSON.</text>')
    o.append("</svg>")
    (OUT / "er_conceptual.svg").write_text("\n".join(o))


# =============================================================================
# 2. Logical schema (crow's foot)
# =============================================================================
TABLES = {
    # name: [(column, type, flags)]  flags: P=primary key, F=foreign key, U=unique, N=nullable
    "user_account": [("db_username", "varchar(63)", "P"), ("person_id", "integer", "FU"), ("created_at", "timestamptz", "")],
    "person": [("person_id", "integer", "P"), ("first_name", "varchar(50)", ""), ("last_name", "varchar(50)", ""),
               ("date_of_birth", "date", ""), ("gender", "char(1)", "N"), ("email", "email_address", "U"),
               ("phone", "phone_number", "N"), ("city", "varchar(60)", "N"), ("country_code", "char(2)", "N"),
               ("created_at", "timestamptz", ""), ("updated_at", "timestamptz", "")],
    "instructor": [("instructor_id", "integer", "PF"), ("employee_number", "char(7)", "U"), ("dept_id", "smallint", "F"),
                   ("academic_rank", "varchar(20)", ""), ("hire_date", "date", ""), ("office", "varchar(20)", "N"),
                   ("is_active", "boolean", "")],
    "department": [("dept_id", "smallint", "P"), ("dept_code", "varchar(6)", "U"), ("dept_name", "varchar(80)", "U"),
                   ("faculty_name", "varchar(80)", ""), ("building", "varchar(40)", "N"), ("phone", "phone_number", "N"),
                   ("established_year", "smallint", "N"), ("chair_id", "integer", "FN")],
    "student": [("student_id", "integer", "PF"), ("student_number", "char(9)", "U"), ("program_id", "smallint", "F"),
                ("admit_term_id", "smallint", "F"), ("advisor_id", "integer", "FN"), ("student_status", "varchar(10)", "")],
    "student_hold": [("hold_id", "integer", "P"), ("student_id", "integer", "F"), ("hold_type", "varchar(12)", ""),
                     ("reason", "varchar(200)", ""), ("placed_on", "date", ""), ("released_on", "date", "N")],
    "program": [("program_id", "smallint", "P"), ("program_code", "varchar(10)", "U"), ("program_name", "varchar(100)", ""),
                ("degree_level", "varchar(4)", ""), ("dept_id", "smallint", "F"), ("total_credits_required", "numeric(5,1)", ""),
                ("upper_level_from", "smallint", ""), ("min_upper_level_credits", "numeric(5,1)", ""),
                ("min_cgpa", "gpa_value", ""), ("max_credits_per_term", "numeric(3,1)", ""), ("duration_terms", "smallint", ""),
                ("is_active", "boolean", "")],
    "program_course": [("program_id", "smallint", "PF"), ("course_id", "integer", "PF"), ("requirement_type", "varchar(9)", ""),
                       ("recommended_term", "smallint", "N")],
    "course": [("course_id", "integer", "P"), ("course_code", "varchar(10)", "U"), ("title", "varchar(120)", ""),
               ("description", "text", "N"), ("dept_id", "smallint", "F"), ("credits", "credit_value", ""),
               ("course_level", "smallint GENERATED", ""), ("is_active", "boolean", "")],
    "course_prerequisite": [("course_id", "integer", "PF"), ("prereq_course_id", "integer", "PF"), ("min_grade", "varchar(2)", "F")],
    "grade_scale": [("grade_code", "varchar(2)", "P"), ("grade_points", "numeric(3,2)", "N"), ("min_percent", "numeric(5,2)", "N"),
                    ("is_passing", "boolean", ""), ("counts_in_gpa", "boolean", ""), ("earns_credit", "boolean", ""),
                    ("description", "varchar(40)", ""), ("sort_order", "smallint", "U")],
    "academic_term": [("term_id", "smallint", "P"), ("term_year", "smallint", ""), ("season", "varchar(6)", ""),
                      ("term_code", "char(6) GENERATED", "U"), ("start_date", "date", ""), ("end_date", "date", ""),
                      ("add_drop_deadline", "date", ""), ("withdrawal_deadline", "date", ""), ("term_status", "varchar(17)", "")],
    "classroom": [("room_id", "smallint", "P"), ("building", "varchar(40)", ""), ("room_number", "varchar(10)", ""),
                  ("capacity", "smallint", ""), ("room_type", "varchar(10)", "")],
    "course_section": [("section_id", "integer", "P"), ("course_id", "integer", "F"), ("term_id", "smallint", "F"),
                       ("section_number", "char(3)", ""), ("instructor_id", "integer", "FN"), ("room_id", "smallint", "FN"),
                       ("capacity", "smallint", ""), ("delivery_mode", "varchar(9)", ""), ("section_status", "varchar(9)", "")],
    "section_meeting": [("section_id", "integer", "PF"), ("day_of_week", "smallint", "P"), ("start_time", "time", "P"),
                        ("end_time", "time", ""), ("meeting_type", "varchar(8)", "")],
    "enrollment": [("enrollment_id", "integer", "P"), ("student_id", "integer", "F"), ("section_id", "integer", "F"),
                   ("enrollment_status", "varchar(9)", ""), ("grading_basis", "varchar(9)", ""), ("enrolled_at", "timestamptz", ""),
                   ("status_changed_at", "timestamptz", ""), ("grade_code", "varchar(2)", "FN"), ("grade_posted_at", "timestamptz", "N")],
    "waitlist": [("student_id", "integer", "PF"), ("section_id", "integer", "PF"), ("requested_at", "timestamptz", "")],
    "assessment": [("assessment_id", "integer", "P"), ("section_id", "integer", "F"), ("title", "varchar(60)", ""),
                   ("assessment_type", "varchar(12)", ""), ("weight_percent", "numeric(5,2)", ""), ("max_score", "numeric(6,2)", ""),
                   ("due_date", "date", "N")],
    "assessment_score": [("assessment_id", "integer", "PF"), ("enrollment_id", "integer", "PF"), ("score", "numeric(6,2)", ""),
                         ("graded_at", "timestamptz", "")],
    "grade_audit": [("audit_id", "bigint", "P"), ("enrollment_id", "integer", "F"), ("old_grade", "varchar(2)", "N"),
                    ("new_grade", "varchar(2)", "N"), ("changed_by", "text", ""), ("changed_at", "timestamptz", ""),
                    ("reason", "varchar(200)", "N")],
    "term_standing": [("student_id", "integer", "PF"), ("term_id", "smallint", "PF"), ("credits_attempted", "numeric(5,1)", ""),
                      ("credits_earned", "numeric(5,1)", ""), ("gpa_credits", "numeric(5,1)", ""), ("term_gpa", "gpa_value", "N"),
                      ("cumulative_gpa", "gpa_value", "N"), ("cumulative_credits", "numeric(5,1)", ""),
                      ("standing", "varchar(10)", ""), ("computed_at", "timestamptz", "")],
    "degree_award": [("award_id", "integer", "P"), ("student_id", "integer", "F"), ("program_id", "smallint", "F"),
                     ("term_id", "smallint", "F"), ("award_date", "date", ""), ("final_cgpa", "gpa_value", ""),
                     ("total_credits", "numeric(5,1)", ""), ("honors", "varchar(15)", "N")],
}

# child table, fk column -> parent table, parent column
FKS = [
    ("user_account", "person_id", "person", "person_id"),
    ("instructor", "instructor_id", "person", "person_id"),
    ("student", "student_id", "person", "person_id"),
    ("instructor", "dept_id", "department", "dept_id"),
    ("department", "chair_id", "instructor", "instructor_id"),
    ("student", "program_id", "program", "program_id"),
    ("student", "admit_term_id", "academic_term", "term_id"),
    ("student", "advisor_id", "instructor", "instructor_id"),
    ("student_hold", "student_id", "student", "student_id"),
    ("program", "dept_id", "department", "dept_id"),
    ("program_course", "program_id", "program", "program_id"),
    ("program_course", "course_id", "course", "course_id"),
    ("course", "dept_id", "department", "dept_id"),
    ("course_prerequisite", "course_id", "course", "course_id"),
    ("course_prerequisite", "prereq_course_id", "course", "course_id"),
    ("course_prerequisite", "min_grade", "grade_scale", "grade_code"),
    ("course_section", "course_id", "course", "course_id"),
    ("course_section", "term_id", "academic_term", "term_id"),
    ("course_section", "instructor_id", "instructor", "instructor_id"),
    ("course_section", "room_id", "classroom", "room_id"),
    ("section_meeting", "section_id", "course_section", "section_id"),
    ("enrollment", "student_id", "student", "student_id"),
    ("enrollment", "section_id", "course_section", "section_id"),
    ("enrollment", "grade_code", "grade_scale", "grade_code"),
    ("waitlist", "student_id", "student", "student_id"),
    ("waitlist", "section_id", "course_section", "section_id"),
    ("assessment", "section_id", "course_section", "section_id"),
    ("assessment_score", "assessment_id", "assessment", "assessment_id"),
    ("assessment_score", "enrollment_id", "enrollment", "enrollment_id"),
    ("grade_audit", "enrollment_id", "enrollment", "enrollment_id"),
    ("term_standing", "student_id", "student", "student_id"),
    ("term_standing", "term_id", "academic_term", "term_id"),
    ("degree_award", "student_id", "student", "student_id"),
    ("degree_award", "program_id", "program", "program_id"),
    ("degree_award", "term_id", "academic_term", "term_id"),
]
ONE_TO_ONE = {("user_account", "person_id"), ("instructor", "instructor_id"), ("student", "student_id")}

COLW, GAP = 250, 128
X = [30 + i * (COLW + GAP) for i in range(6)]
LAYOUT = {   # table: (column index, top y below the routing corridor)
    "user_account": (0, 0), "person": (0, 110), "grade_scale": (0, 350), "classroom": (0, 550),
    "instructor": (1, 0), "student": (1, 170), "student_hold": (1, 320), "department": (1, 460),
    "degree_award": (2, 0), "term_standing": (2, 190), "program": (2, 410),
    "enrollment": (3, 0), "waitlist": (3, 200), "grade_audit": (3, 290), "program_course": (3, 460),
    "course_section": (4, 0), "assessment_score": (4, 210), "assessment": (4, 320), "course": (4, 490),
    "academic_term": (5, 0), "section_meeting": (5, 210), "course_prerequisite": (5, 340),
}
ROW, HEAD = 17, 26
LINE = "#486581"


def logical():
    def height(t):
        return HEAD + ROW * len(TABLES[t]) + 6

    def row_off(t, col):
        idx = [c for c, _, _ in TABLES[t]].index(col)
        return HEAD + ROW * idx + ROW / 2 + 1

    body_h = max(y + height(t) for t, (_, y) in LAYOUT.items())

    # ---- pass 1: decide the route skeleton of every foreign key ------------
    routes = []
    for child, col, parent, pcol in FKS:
        cci, cy0 = LAYOUT[child]
        pci, py0 = LAYOUT[parent]
        y1 = cy0 + row_off(child, col)
        y2 = py0 + row_off(parent, pcol)
        if cci == pci:                         # same column: loop through one gap
            g = cci if cci < 5 else 4
            routes.append(dict(kind="same", child=child, parent=parent, col=col, g=g, y1=y1, y2=y2,
                               side="right" if cci < 5 else "left"))
        elif abs(cci - pci) == 1:              # neighbouring columns: one lane in between
            routes.append(dict(kind="adj", child=child, parent=parent, col=col, g=min(cci, pci), y1=y1, y2=y2))
        else:                                  # long link: gap -> corridor -> gap
            gc = cci if pci > cci else cci - 1
            gp = pci - 1 if pci > cci else pci
            corr = "top" if (y1 + y2) / 2 < body_h * 0.55 else "bottom"
            routes.append(dict(kind="long", child=child, parent=parent, col=col, gc=gc, gp=gp,
                               y1=y1, y2=y2, corr=corr))

    # ---- pass 2: assign lanes ----------------------------------------------
    gap_lanes = {g: [] for g in range(5)}
    for i, r in enumerate(routes):
        if r["kind"] in ("same", "adj"):
            gap_lanes[r["g"]].append((i, "m", min(r["y1"], r["y2"])))
        else:
            gap_lanes[r["gc"]].append((i, "c", r["y1"]))
            gap_lanes[r["gp"]].append((i, "p", r["y2"]))
    lane_x = {}
    for g, items in gap_lanes.items():
        items.sort(key=lambda t: t[2])
        n = len(items)
        step = min(9.0, (GAP - 36) / max(n - 1, 1))
        left = X[g] + COLW + 18 + (GAP - 36 - step * (n - 1)) / 2
        for k, (i, role, _) in enumerate(items):
            lane_x[(i, role)] = left + k * step
    top_n = sum(1 for r in routes if r["kind"] == "long" and r["corr"] == "top")
    bot_n = sum(1 for r in routes if r["kind"] == "long" and r["corr"] == "bottom")
    TOP = 22 + top_n * 8 + 14                 # tables start below the top corridor
    top_i = bot_i = 0
    for r in sorted((r for r in routes if r["kind"] == "long"), key=lambda r: -abs(r["gc"] - r["gp"])):
        if r["corr"] == "top":
            r["yc"] = 22 + top_i * 8
            top_i += 1
        else:
            r["yc"] = TOP + body_h + 16 + bot_i * 8
            bot_i += 1

    box = {t: (X[ci], TOP + y, COLW, height(t), ci) for t, (ci, y) in LAYOUT.items()}
    W = X[-1] + COLW + 30
    H = TOP + body_h + 16 + bot_n * 8 + 52

    # ---- pass 3: build polylines --------------------------------------------
    paths = []
    for i, r in enumerate(routes):
        cx, cy, cw, ch, cci = box[r["child"]]
        px, py, pw, ph, pci = box[r["parent"]]
        y1, y2 = TOP + r["y1"], TOP + r["y2"]
        if r["kind"] == "same":
            xl = lane_x[(i, "m")]
            if r["side"] == "right":
                pts = [(cx + cw, y1), (xl, y1), (xl, y2), (px + pw, y2)]
            else:
                pts = [(cx, y1), (xl, y1), (xl, y2), (px, y2)]
        elif r["kind"] == "adj":
            xl = lane_x[(i, "m")]
            ce = cx + cw if pci > cci else cx
            pe = px if pci > cci else px + pw
            pts = [(ce, y1), (xl, y1), (xl, y2), (pe, y2)]
        else:
            xc, xp, yc = lane_x[(i, "c")], lane_x[(i, "p")], r["yc"]
            ce = cx + cw if pci > cci else cx
            pe = px if pci > cci else px + pw
            pts = [(ce, y1), (xc, y1), (xc, yc), (xp, yc), (xp, y2), (pe, y2)]
        nullable = "N" in dict((c, f) for c, _, f in TABLES[r["child"]])[r["col"]]
        paths.append((pts, (r["child"], r["col"]) in ONE_TO_ONE, nullable))

    o = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{int(H)}" viewBox="0 0 {W} {int(H)}" font-family="{FONT}">',
         f'<rect width="{W}" height="{int(H)}" fill="#ffffff"/>']
    for pts, one2one, optional in paths:
        d = " ".join(f"{x:.1f},{y:.1f}" for x, y in pts)
        o.append(f'<polyline points="{d}" fill="none" stroke="#ffffff" stroke-width="3.2"/>')
        o.append(f'<polyline points="{d}" fill="none" stroke="{LINE}" stroke-width="1.15"/>')
        (x0, y0), (x1, _) = pts[0], pts[1]
        s = 1 if x1 > x0 else -1
        if one2one:     # child end of a 1:1 (subtype / account) link: bar + circle (zero or one)
            o.append(f'<line x1="{x0 + s * 6}" y1="{y0 - 6}" x2="{x0 + s * 6}" y2="{y0 + 6}" stroke="#243b53" stroke-width="1.4"/>')
            o.append(f'<circle cx="{x0 + s * 13}" cy="{y0}" r="3.6" fill="#ffffff" stroke="#243b53" stroke-width="1.2"/>')
        else:           # child end: crow's foot (many)
            o.append(f'<path d="M{x0 + s * 11},{y0} L{x0},{y0 - 6} M{x0 + s * 11},{y0} L{x0},{y0 + 6} M{x0 + s * 11},{y0} L{x0},{y0}" '
                     f'stroke="#243b53" stroke-width="1.3" fill="none"/>')
        (xn, yn), (xp, _) = pts[-1], pts[-2]
        s = 1 if xp > xn else -1
        o.append(f'<line x1="{xn + s * 6}" y1="{yn - 6}" x2="{xn + s * 6}" y2="{yn + 6}" stroke="#243b53" stroke-width="1.4"/>')
        if optional:    # parent end: zero-or-one when the FK column is nullable
            o.append(f'<circle cx="{xn + s * 13}" cy="{yn}" r="3.6" fill="#ffffff" stroke="#243b53" stroke-width="1.2"/>')
        else:           # parent end: exactly one
            o.append(f'<line x1="{xn + s * 10}" y1="{yn - 6}" x2="{xn + s * 10}" y2="{yn + 6}" stroke="#243b53" stroke-width="1.4"/>')

    for t, (x, y, w, h, ci) in box.items():
        o.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="5" fill="#ffffff" stroke="#2f6fb2" stroke-width="1.5"/>')
        o.append(f'<path d="M{x},{y + HEAD} V{y + 5} Q{x},{y} {x + 5},{y} H{x + w - 5} Q{x + w},{y} {x + w},{y + 5} V{y + HEAD} Z" fill="#2f6fb2"/>')
        o.append(f'<text x="{x + 10}" y="{y + 18}" font-size="13" font-weight="700" fill="#ffffff">{escape(t)}</text>')
        for i, (c, typ, fl) in enumerate(TABLES[t]):
            ry = y + HEAD + ROW * i + 13
            if i % 2:
                o.append(f'<rect x="{x + 1}" y="{ry - 12}" width="{w - 2}" height="{ROW}" fill="#f0f4f8"/>')
            tag = ("PK" if "P" in fl else "") + (" FK" if "F" in fl else "")
            tag = tag.strip() or ("UQ" if "U" in fl else "")
            color = "#b42318" if "P" in fl else ("#2f6fb2" if "F" in fl else MUTED)
            o.append(f'<text x="{x + 8}" y="{ry}" font-size="9.5" font-weight="700" fill="{color}">{tag}</text>')
            weight = "700" if "P" in fl else "400"
            deco = ' text-decoration="underline"' if "P" in fl else ""
            q = "<tspan fill='#9aa5b1'> ?</tspan>" if "N" in fl else ""
            o.append(f'<text x="{x + 40}" y="{ry}" font-size="11" font-weight="{weight}" fill="{INK}"{deco}>{escape(c)}{q}</text>')
            o.append(f'<text x="{x + w - 8}" y="{ry}" font-size="10" fill="{MUTED}" text-anchor="end" '
                     f'font-family="{MONO}">{escape(typ)}</text>')
    o.append(f'<text x="30" y="{H - 30:.0f}" font-size="11" fill="{MUTED}">Crow\'s-foot notation: fork = many, bar = exactly one, '
             f'circle = optional (zero or one).  PK = primary key, FK = foreign key, UQ = unique, ? = nullable.</text>')
    o.append(f'<text x="30" y="{H - 12:.0f}" font-size="11" fill="{MUTED}">Figure 2 - Logical relational schema '
             f'({len(TABLES)} tables, {len(FKS)} foreign keys) as implemented in PostgreSQL schema "academic".</text>')
    o.append("</svg>")
    (OUT / "er_logical.svg").write_text("\n".join(o))
    return W, int(H)


if __name__ == "__main__":
    chen()
    logical()
    print("written", OUT / "er_conceptual.svg", "and", OUT / "er_logical.svg")
