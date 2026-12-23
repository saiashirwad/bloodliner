<img src="assets/icon.svg" width="64" height="64" alt="">

# Bloodliner

An outliner for Mac, written in [Blood](https://blood-lang.org). Your notes are ordinary Markdown files in a folder you choose, and lines you don't change are saved back exactly as they were.

![The Welcome note, with folders on the left](assets/screenshot.png)

It's new and still changing. Keep a backup of notes you care about.

## Install it

You need a Mac with Apple silicon, [Blood](https://blood-lang.org), and Xcode's command line tools.

```sh
git clone https://github.com/saiashirwad/bloodliner && cd bloodliner
tools/bundle.sh --install
```

That builds Bloodliner.app and puts it in Applications. To try it on another folder of notes without installing, run `blood run -- path/to/notes`.

## What it does

- **Outline:** rows inside rows. Fold them, move them, look at just one, or select several and change them together.
- **Links:** type `[[` to link to a note. Each note lists what links to it, and links keep working when you rename or move notes.
- **Formatting:** bold, italic, code, highlights, headings, quotes, numbered lists, to-dos and #tags. You see the result, and the Markdown shows only where you're typing.
- **Code:** type ` ``` ` and a language, then Enter. A block is one row, however long it is. It's coloured, and Tab and Enter work like they do in a code editor.
- **Pictures:** paste one, or drop it on the window. It's saved next to the note.
- **Folders:** drag notes between them in the sidebar.
- **⌘K:** finds notes, words inside notes, and everything the app can do.
- **Other apps:** edit the same files anywhere. Changes show up within seconds, and if both of you changed a note, both versions are kept.

## Keys

| Key | Does |
|---|---|
| ⌘K | Find anything |
| ⌘N, ⌘D | New note, today's note |
| ⌘O, ⌘[ , ⌘] | Follow the link at the caret, go back, go forward |
| ⌘R, ⇧⌘M | Rename the note, move it |
| ⌘\ | Hide the sidebar |
| Tab, ⇧Tab | Move the row in or out |
| ⌥↑, ⌥↓ | Move the row up or down |
| ⌘↑, ⌘↓ | Fold, unfold |
| ⌘. and ⌘, | Look at just this row, step back out |
| ⌘⏎ | To do, then done, then neither |
| Esc, then ⇧↑ or ⇧↓ | Select whole rows |
| ⇧⌘⌫ | Delete the row and everything in it |
| ⌘B, ⌘I, ⌘E, ⇧⌘H, ⇧⌘S | Bold, italic, code, highlight, strikethrough |
| ⇧⌘8, ⇧⌘7, ⇧⌘0 | Bullet, number, plain text |
| ⇧⌘E | Turn rows into a block of code, or back into rows |
| ⌘⏎ in code | Go on below it |

## The code

| File | What's in it |
|---|---|
| `outline.blood` | Rows, and every edit to them |
| `markdown.blood`, `inline.blood` | Reading and writing files, and the formatting inside a row |
| `code.blood` | Blocks of code: typing in them, and their colours |
| `library.blood`, `sync.blood` | The folder of notes, its links, and changes made by other apps |
| `page.blood`, `wrap.blood` | Where everything on the page goes |
| `app.blood` | What every key, click and message does |
| `draw.blood`, `sidebar.blood`, `palette.blood`, `suggest.blood`, `pictures.blood`, `emoji.blood` | What you see |
| `files.blood` | Saving without losing a file's tags or dates, and files dropped on the window |
| `main.blood` | The window |

`blood test` runs the tests. Two of them are proofs. `spec_tests.blood` tries every command in every outline of up to four rows, or three with code in them, and `sync_tests.blood` tries every order in which you, another app and saving can take turns. Most of the rest make up random notes and edits. To try thousands:

```sh
blood test -k "moving notes never breaks a link" --seeds 5000
```
