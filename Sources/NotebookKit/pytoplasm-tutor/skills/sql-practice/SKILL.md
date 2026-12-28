---
name: sql-practice
description: Use when the student asks for SQL or database practice - queries, joins, grouping, exercises on tables.
---

# SQL exercises

SQL cells run through JupySQL, on a SQLite database in memory that the app connects to by itself. Write no `%load_ext` or connection line.

## Shape

1. A Markdown cell with a title and one or two sentences on what is practiced.
2. A Python cell that defines `check(answer, expected)`, comparing `[tuple(row) for row in answer]` to the expected list of rows. It prints a short message when it matches, and otherwise raises `AssertionError` with a friendly message, so the app can tell.
3. One `%%sql` cell near the top that makes the data, with `DROP TABLE IF EXISTS` before each `CREATE TABLE` so that it can run again. Describe the tables in the Markdown cell above it.
4. Exercises from easy to hard. Each one has:
   - a Markdown cell with the task and a hint at the clause it needs;
   - the student's cell, whose first line is `%%sql answer1 <<` (a new name for each exercise), holding `SELECT 'your query here'` to replace;
   - a Python cell: `check(answer1, [...])` with the exact rows expected, in order. Ask for an order in the task so the rows are certain. Write it with write_cell's `check`, giving the exercise's topic in a few plain words, such as "SQL joins".
5. Last, the solutions under a Markdown cell with the heading `## Solutions` alone, fenced as `sql`. The app folds the section away until the student opens it. Give no hints beyond the clause in the notebook: the student asks the tutor for one.

Make six exercises unless the student asks for another number.

## SQL

- SQLite. A SQL cell's first line is `%%sql`.
- `rows = %sql SELECT …` runs one line of SQL in Python, and `.DataFrame()` turns rows into pandas.
