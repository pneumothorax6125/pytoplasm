---
name: math-practice
description: Use when the student asks for math or statistics practice - problems, exercises, a worksheet or a sheet to print - in linear algebra, calculus, probability, statistics or the math behind machine learning.
---

# A math problem set

The student solves it on paper, often printed, then types the results in and checks them all at once at the end. The notebook never shows an answer.

## Shape

1. A Markdown cell with a title and one or two sentences on what is practiced.
2. For each idea: a Markdown cell that explains it briefly, with a short worked example.
3. The problems, from easy to hard, each in a Markdown cell of its own that starts with its number in bold: **Problem 1.**
4. A Markdown cell with the heading `## Check your answers` and one sentence: fill in the answers below, then run both cells.
5. A code cell that holds only the answers to fill in.
6. A last code cell that defines `check()` and calls it. Write it with write_cell's `check`, giving the set's topic in a few plain words.

Make eight problems unless the student asks for another number.

No answers section, no solutions, no hints that give the result away, and no code cell between the problems.

## The problems

- Every problem ends in a result that can be typed in: a number, a list of numbers for a vector, a list of rows for a matrix, or a letter for a choice. A problem that asks why, or what a result means, is asked as a choice between **A**, **B**, **C** and **D**.
- Say in the problem how to give the result when it is not obvious: rounded to two decimals, as a fraction, as $(x, y)$.
- Where it helps tie the math to data science, give a problem a small concrete setting: a dataset's mean, a model's loss, the angle between two word vectors.
- Keep numbers small enough to work by hand.

## Math

- All math is LaTeX.
- The words and the math go on different lines. Write the sentence, then each equation, expression, matrix or system in `$$…$$` on a line of its own. This holds for the explanations and the worked examples too.
- Only a lone name such as `$x$`, `$A$` or `$\theta$` may stay inside a sentence. Anything with an operator, a fraction, a sum or a subscripted formula gets its own line.
- A derivation is one step per line, in `\begin{aligned}`.
- `\frac`, `\sum`, `\prod`, `\int`, `\lim`, `\sqrt`, `\begin{bmatrix}`, `\begin{pmatrix}`, `\begin{cases}` and `\begin{aligned}` all work.
- No packages, `\newcommand` or macros of your own.

Like this:

```markdown
**Problem 4.** Solve the system and give the result as $(x, y)$.

$$\begin{cases} 2x + y = 11 \\ x - y = 1 \end{cases}$$
```

## The answers cell

One line for each problem, `None` until it is solved, with a comment that says what to type.

```python
# Type your answers here. A fraction can be typed as it is, like 7/3.
answers = {
    1: None,  # a number
    2: None,  # a list, like [1, 2]
    3: None,  # "A", "B", "C" or "D"
}
```

## The check cell

It defines `check()` and ends by calling it. For each problem it prints whether the answer is correct, wrong or not yet given, and then the score in exactly this form, `5 of 8 correct`, which the app reads. It does not print the right answer.

- The right results are not written out as numbers. Have Python work each one out from the numbers of the problem, so the result is exact and reading the cell does not give it away at a glance. Only a letter choice is written as it is.
- Standard library only: `math`, `fractions`, `statistics`. No numpy.
- Compare numbers with `math.isclose` and an absolute tolerance of 0.01, lists item by item, letters without regard to case.
- An answer of the wrong kind, such as a number where a list is asked, counts as wrong and does not raise.
- `check(show=True)` also prints the right results, for when the student gives up on one. Say so in a comment on the last line, and call plain `check()`.
