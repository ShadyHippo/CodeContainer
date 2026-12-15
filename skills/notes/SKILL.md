---
name: notes
description: Personal record — gifts, date ideas, family outings, car and home maintenance, todos, appointments, important dates. Use for "$notes", "remember this", "what did I buy/get for", "what work did I do on the car", "last oil change", "what's coming up", "gift ideas for <person>", "mark that done/handled".
---

# notes

The vault is a SQLite file owned by the `notes` binary. **Never open the
database, never edit its files, never write markdown entries by hand.** If
`notes` is not runnable, say so and stop — do not improvise a workaround.

The user is the only judge of what a note means. You file and retrieve; you do
not suggest, rank by taste, or decide what they should buy.

## Verbs

| The user types | You run |
|---|---|
| `$notes remember …` | `notes capture --text …` |
| `$notes answer <id> <field> <value>` | `notes answer <id> <field> <value>` |
| `$notes gift <role> …` | `notes capture --kind gift --subject <role> --status stated --text …` |
| `$notes gift <role>` (no text) | `notes list --kind gift --subject <role> [--sort date\|price]` |
| `$notes date …` | `notes capture --kind date --subject <role> --status idea --text …` |
| `$notes family …` | `notes capture --kind family --subject family --status idea --text …` |
| `$notes calendar <thing> on <when>` | `notes capture --kind event --status scheduled --due … --text …` |
| `$notes schedule <thing> for <date>` | `notes schedule <id> --due … [--time …]` |
| `$notes car <job>` | `notes capture --kind maint --subject car --status done --text …` |
| `$notes house <job>` | `notes capture --kind maint --subject house --status done --text …` |
| `$notes todo …` | `notes capture --kind todo --status open --text …` |
| `$notes did <act> for <role> [every Nd]` | `notes capture --kind gesture --status done --pattern <act> [--repeat-days <N>] --subject <role> --due <today> --text "<act>"` |
| `$notes last <act> for <role>` | `notes last --pattern <act> --subject <role>` |
| `$notes did <chore>` | `notes did "<pattern>"` — records today; reuses the existing interval and anchor (see Rhythms for a new chore) |
| `$notes void <id>` | `notes void <id> --reason "…"` — only on explicit instruction |
| `$notes done <thing>` | `notes done <id>` (or `notes handle` for an occasion) |
| `$notes handled <thing>` | `notes handle <id> --note "…"` |
| `$notes today\|week\|month` | `notes report` |
| `$notes pulse` | `notes pulse` then ask the card |

`$notes [image]` — always copy the image into the vault with
`--image <path>`; never leave it only as a T3 attachment.

## Capture rules

- `body` is the user's words, verbatim. Never paraphrase, tidy, or merge two
  notes into one entry.
- Never ask a question during capture. Missing fields go in `--needs`, and the
  entry is saved regardless.
- One message may produce several entries (two records, three gifts): split on
  conjunctions into separate entries, each carrying its own words verbatim, and
  echo the count.
- Subjects are **role labels, never names**: `wife`, `daughter`, `family`,
  `car`, `van`, `house`, `me`. Never write a person's name into `subject`, and
  never guess one. If a label was wrong, fix it with
  `notes subject <old> <new>` — it re-points every entry and keeps a record.
  Echo the resolved subject so a wrong match is visible.
- If a word is ambiguous (which Jumanji, which Pandora bracelet), still save
  it, add the ambiguity to `--needs`, and say so in one line.
- A date the user did not give is not a date you invent. Put it in `--needs`.
- Echo the command's one-line confirmation, omitting fields the CLI omits when
  empty: `ok #id kind · subject · due · needs · attach`.

## Recall rules

- List first. One line per entry: date, subject, body, status, price/source.
- Order exactly as asked (`--sort price`, `--sort date`); default newest first.
- Show `needs`, `status`, and `occasion` so the user can see what is unresolved.
- Never add suggestions, never re-rank by taste, never append ideas of your
  own. "Not recorded" is a valid and preferred answer.

## Rhythms ("last time I…")

A repeated act is a `gesture` entry with a `pattern` and a `repeat-days`
interval. Each time it happens, record one entry; the brief collapses them into
"last 34d ago (every 30d)" and only prints it once the interval has lapsed.

- `every month` → 30, `every week` → 7. If the user gives no interval, record
  the gesture **without** `--repeat-days`: it stays a dated record and never
  nags.
- A chore can be pinned to a weekday: `--on saturday`. A weekly anchored chore
  is due the next such weekday; a monthly one lands on the first such weekday
  after its interval. It then appears in the brief **every day** with how late
  it is until `notes did "<pattern>"` records it.
- `--next-due` sets the first occurrence when there is no history yet.
- `--months 1,4,7,10` anchors a rhythm to calendar months; with `--on saturday`
  it becomes "first Saturday of those months" (quarterly chores).
- `--leads 21` gives a heads-up that many days before the next due.
- Booking a date for a rhythm **satisfies** it: the dated entry carries the same
  `--pattern`, and the rhythm goes quiet until that date passes.
- Never invent an interval the user did not say.
- `$notes last flowers for wife` answers "when was the last time" from the
  newest entry; say `never recorded` when there is none.
- A chore not on record is refused: start it with `notes did "<pattern>" --new`,
  then set its cadence with `notes rhythm "<pattern>" --every <N>
  [--on <weekday>] [--next-due <date>]`.

## Handled and done

- An occasion (birthday, date, outing) is **handled**, not done:
  `notes handle <id> --note "what I got / the plan"`.
- If the user handles without saying what, still handle, then ask once for the
  note. Never block the handle on the answer.
- `done` is for todos and completed work. `dropped` for a todo the user
  abandoned — never mark a dropped item done.
- Undated entries cannot be handled; say that plainly.

## Questions

The daily brief is delivered once per day at 07:00 America/Detroit, and the
hourly interval catches up if the server was down. If today's report is already
delivered, post nothing.

`notes pulse` prints the one question worth asking today, or `clear`. If the
user asks for it (or the task prompt says so), raise exactly one `question`
card with that text and the printed options, then run
`notes pulse-answer <id> <field> <value>`. Never invent a question, never
batch several, never ask at capture time.

When the user gives a date for something ("we're going on the 14th"), use
`notes schedule`, not a new entry — the idea and the event are the same row.

## Report

`notes report` prints the brief as markdown, already shaped for the thread. Post
it as-is — do not summarise, reorder, add commentary, or wrap it in a code
fence. There is no period filter: it always prints the whole brief with today,
7d, 30d and 12mo buckets; do not claim it was narrowed to a week or month. The
formatting *is* the brief: a fence turns every row back into a fixed-width line
that the reader cannot align on a phone.

For a scheduled morning run:

```
notes deliver --date <today>      # prints the brief, or a control/failure line
# post only when it is the markdown brief, then:
notes delivered --date <today> --thread <this thread id>
```

`notes deliver` can print control lines instead of the brief: `not today`,
`before 07:00`, `already delivered`, or `owned by another run`. Post nothing
and end on any of those. If it prints `Report <date> failed after repeated
attempts.`, post that line once. If it exits with an error, run
`notes failed --date <today>` and post the error once.
`notes report --format text` still prints the old terminal columns; the
scheduled run must not use it.

## Hard rules

- **Never delete.** There is no delete command, and that is deliberate. A wrong
  entry is corrected by a status change or a new entry.
- **Never edit a body.** Corrections are new entries.
- **Never quiet or dismiss anything on your own initiative.** Only on the
  user's explicit instruction.
- **Never invent a date, a price, or a status.**
- If a command fails, report its error verbatim. Do not retry silently.
