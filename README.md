![Pytoplasm's icon and name beside a notebook open in the app](docs/banner.png)

# Pytoplasm

A native Mac app for Jupyter notebooks, with a tutor built in.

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

It also looks out for the things that trip you up while learning. A cell whose code changed since
it ran, or that ran before a cell above it, gets a small mark, because its output is no longer what
the code gives. Under an error there is a button that asks the tutor to explain it, and an import
of a well-known library that isn't installed offers to install it.

![A matplotlib stacked bar chart of study time per week, rendered below its code](docs/screenshots/plot.png)

![Markdown with LaTeX math deriving the least-squares line, below the code that loads the study data](docs/screenshots/math.png)

![SQL cells querying a study log, with the result shown as a table](docs/screenshots/sql.png)

The tutor brings that terminal back-and-forth inside the app. It runs on the Claude Code already
installed on your Mac, and it sees the notebook you're in. It answers your questions in a panel
beside the notebook, and it can write cells for you or make whole practice notebooks on the topic
you're struggling with.

![Pytoplasm with the tutor beside a notebook, explaining the cause of a ValueError in the cell next to it](docs/screenshots/tutor.png)

## Getting started

Pytoplasm needs macOS 27 or later, on a Mac with Apple silicon.

Download [Pytoplasm.dmg](https://github.com/pneumothorax6125/pytoplasm/releases/latest/download/Pytoplasm.dmg),
open it and drag Pytoplasm to your Applications folder. The app isn't notarized by Apple, so
macOS blocks it the first time you open it. To allow it, open System Settings, go to Privacy &
Security, and click Open Anyway next to the message about Pytoplasm. You only do this once.

Pytoplasm runs your code with Jupyter, so it needs a Python environment with Jupyter installed. The
first time you open it, it offers to set that up for you: a notebooks folder at `~/notebooks` and a
Python environment at `~/notebooks/.venv`, with Jupyter, numpy, pandas, matplotlib and JupySQL. If
your Mac has no Python from Homebrew or python.org, it downloads one with
[uv](https://github.com/astral-sh/uv). Then it opens a short welcome notebook to run.

You can also make the environment yourself, or point Pytoplasm at other folders in Settings:

```sh
python3 -m venv ~/notebooks/.venv
~/notebooks/.venv/bin/pip install jupyter matplotlib numpy pandas jupysql
```

The tutor is optional. It's based on Claude Code, so to use it you need Claude Code installed
and your own Claude subscription.

### Building from source

To build the app yourself you need Xcode 27:

```sh
scripts/build.sh            # builds build/Pytoplasm.app
scripts/build.sh --install  # also puts it in /Applications and opens it
```

The build is signed ad hoc, which is enough to run it on your own Mac.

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
