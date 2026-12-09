<p align="center"><img src="docs/icon.png" width="128" height="128" alt="Pytoplasm's app icon"></p>

# Pytoplasm

A native Mac app for Jupyter notebooks, with a tutor built in.

![Pytoplasm with the tutor beside a notebook, explaining the cause of a ValueError in the cell next to it](docs/screenshots/tutor.png)

I'm trying to learn Python, SQL and the math behind machine learning and data science, mostly
through online courses and lots of practice. All of it happens in Jupyter notebooks. Notebooks
are great for learning, but the tools around them never felt right on a Mac. In the browser, the
notebook is a web page pretending to be an app. Full IDEs go the other way: PyCharm buried the
notebook under so many menus and panels that, as a beginner, I spent more time finding things
than writing code.

So I wanted a notebook app that feels like it belongs on the Mac: native, fast, quiet, with
little on screen besides the work. And I wanted help without leaving it. Whenever I got stuck,
had a question, or needed more practice on a part that didn't click right away, I'd switch to
the terminal, open Claude Code, explain where I was, then copy the answer back into my notebook.
It worked, but it pulled me out of the work every time.

Pytoplasm is what I built instead, and I use it every day as I keep learning. I made it for myself
first. I'm sharing it in case it might be the notebook experience you were looking for too.

## What it does

Pytoplasm opens your `.ipynb` files and runs them on real Jupyter kernels, but the notebook you see
is native SwiftUI, with no web page underneath. Only outputs that are web pages themselves, like
interactive charts, get a small web view of their own. Code cells have completion (off by
default) and a debugger. Markdown renders with LaTeX math. Plots come out sharp, at the size they
were meant to be. There are SQL cells, ipywidgets, find and replace, printing and export.

![A matplotlib stacked bar chart of study time per week, rendered below its code](docs/screenshots/plot.png)

![Markdown with LaTeX math deriving the least-squares line, above the NumPy code that computes it](docs/screenshots/math.png)

![SQL cells querying a study log, with the result shown as a table](docs/screenshots/sql.png)

The tutor brings that terminal back-and-forth inside the app. It runs on the Claude Code already
installed on your Mac, and it sees the notebook you're in. It answers your questions in a panel
beside the notebook, and it can write cells for you or make whole practice notebooks on the topic
you're struggling with.

## Getting started

Pytoplasm needs macOS 27 or later. To build it you need Xcode 27.

Pytoplasm runs your code with Jupyter, so it needs a Python environment with Jupyter installed. By
default it shows the notebooks in `~/notebooks` and looks for Python in `~/notebooks/.venv`. You
can choose other folders in Settings, which can also make the environment for you. Add the
libraries your notebooks use, such as matplotlib for plots and JupySQL for SQL cells:

```sh
python3 -m venv ~/notebooks/.venv
~/notebooks/.venv/bin/pip install jupyter matplotlib numpy pandas jupysql
```

Then build the app:

```sh
scripts/build.sh            # builds build/Pytoplasm.app
scripts/build.sh --install  # also puts it in /Applications and opens it
```

The build is signed ad hoc, which is enough to run it on your own Mac.

The tutor is optional and works through your own Claude Code subscription.

To run the tests, use `swift test`. Many of them run real kernels, so they need the environment
above, with the libraries listed, at `~/notebooks/.venv`.

## Privacy

Your notebooks stay on your Mac. Pytoplasm runs its own Jupyter server locally, protected by a
random token.

When you ask the tutor something, your question and the parts of the notebook it needs go to
Claude, the same as if you'd asked in the terminal.

## License

MIT. See [LICENSE](LICENSE). Third-party code is listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
