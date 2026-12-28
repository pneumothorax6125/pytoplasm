---
name: code-practice
description: Use when the student asks for Python programming practice - exercises, drills or a practice notebook - on any Python topic, numpy, pandas or a library. For SQL use sql-practice, for math use math-practice.
---

# Python exercises

## Shape

1. A Markdown cell with a title and one or two sentences on what is practiced.
2. Each idea explained briefly, with a small example that runs.
3. Exercises from easy to hard. Each one has:
   - a Markdown cell with a clear task;
   - a code cell with starter code in which the student's part is missing;
   - a code cell with `assert` statements that check the student's work and print a short message when it passes. The checks must fail until the exercise is solved. Write it with write_cell's `check`, giving the exercise's topic in a few plain words.
4. Last, the solutions under a Markdown cell with the heading `## Solutions` alone, in Markdown cells with fenced code marked `python`, so that running the notebook does not solve it. Printing starts a new page there, and the app folds the section away until the student opens it. Give no hints in the notebook: the student asks the tutor for one.

Make six exercises unless the student asks for another number.

## Rules

- Everything runs from top to bottom with no files or internet.
- Only the standard library, unless the request is about another package. numpy and pandas are installed.
