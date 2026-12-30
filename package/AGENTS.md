# Whiteboard: instructions for an AI assistant

Whiteboard opens white, frameless windows on the user's Mac that show an HTML page you write. The user can click, type answers, and draw on them, and you can read all of it back.

## Set up (once)
1. Put the command on the PATH. Pick a folder that is already on it, for example:
   `mkdir -p ~/.local/bin && ln -sf /Applications/Whiteboard.app/Contents/MacOS/whiteboard ~/.local/bin/whiteboard`
2. Check it: `whiteboard selftest` prints `ok`.
3. Ask the user before adding the "When to use it" part below to your own instructions file (such as `~/.claude/CLAUDE.md` or `AGENTS.md`), so you remember it next time.

If your commands run in a sandbox, `whiteboard` has to run outside it, because it opens a window.

## When to use it
- A picture beats a paragraph: how a system fits together, a flow, a timeline, before and after, a concept.
- You want the user to pick an option, point at a part, sketch an idea, or type an answer.

Skip it when the answer fits in two lines of text.

## How
1. Write one self-contained HTML file: inline SVG, CSS and a little JavaScript, no outside files. Keep the top 36 px empty (window buttons and drag strip). A big title, short labels, no paragraphs.
2. `whiteboard show FILE.html --w 900 --h 600` prints the board's id and finds an empty spot on screen. Add `--x X --y Y` to place it yourself, or `--free` for no white sheet.
3. Tell the user in one line what is on it and what to do.

| Command | What it does |
|---|---|
| `whiteboard wait ID` | Waits for the Done button, then prints the answers as JSON. Exits 1 if the board was closed first. |
| `whiteboard ink ID` | Path to a picture of the board with the user's drawing on it. |
| `whiteboard say ID "text"` | Shows a speech bubble on the board. |
| `whiteboard note ID` | The last answers or note, any time. |
| `whiteboard list`, `whiteboard close ID` | Open boards, and closing one. |

**Asking questions:** give any `<input>` or `<textarea>` a `data-answer="name"`. The board adds a Done button by itself.
**Buttons:** `wb.note("text")` saves a note you can read. `wb.open("https://…")` opens a link, on a click only.

Close boards that are finished.
