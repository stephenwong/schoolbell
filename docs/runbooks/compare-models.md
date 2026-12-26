# Comparing AI models

SchoolBell uses AI for two jobs: reading a newsletter, and spotting duplicates. The **evals** test how good a model is at each one, using newsletters whose right answers are known. Run them before changing a model, its settings or the prompt.

* **They cost money, so they only run by hand.** They refuse to start in CI. A full reading test of a new model also reads everything with the live model the first time, which costs about 10c for Muse Ember. It stops at $2.
* **They can't touch the live app.** They use none of its database, saved events or daily limit.

## Run a test

1. **Add your OpenRouter key** to `.env.local`, which git ignores, as `OPENROUTER_API_KEY`. It is the only key needed.
2. **Test how a model reads newsletters.** It shows the likely cost and asks before it sends anything.

   ```bash
   bundle exec ruby evals/run.rb muse-ember-medium
   ```

3. **Run the full test** once you are happy with that. Only this one can pass a model.

   ```bash
   bundle exec ruby evals/run.rb muse-ember-medium --all
   ```

4. **Test how a model spots duplicates.** This costs less than 1c.

   ```bash
   bundle exec ruby evals/run.rb d1.3 --duplicates
   ```

The report goes in `working-docs/evals/results/`, which git ignores.

* **Saved answers are used again.** Changing an answer key or the scorer, then running the same command, costs nothing. Changing the prompt or a model's settings asks for new answers.
* **`--retry-failed`** asks again where a saved answer is a failure. The report says so, because failures count against a model.
* **`--without-live`** leaves out the live model, for a quick look. It gives no verdict.

## What a model must do to pass

It reads every newsletter three times, because it can answer differently each time. It must then:

* **Finish every newsletter in time.** One try that runs out of time fails, even if the second try works.
* **Get no dates wrong.** That covers an event on the wrong day, a wrong last day or due date, and an event on a day when the newsletter has nothing.
* **Miss no more than the live model,** both in all the newsletters and in the ones held back. Misses count alone, then together with wrong times. A missing time or last day counts as a wrong time. A read that gives no usable answer misses every must-have event, for either model.
* **State nothing that the newsletter doesn't.** A note on what to bring fails when the key has no `bring` for that event.

Cost, speed, clutter, wrong places and weekly routines are in the report for you to compare, but don't fail a model. Year groups are only checked for weekly routines.

In the report's averages, "Missed", time and cost cover every read. The other rows leave out reads that gave no usable answer.

**Read the notes and ideas at the end of each newsletter's part of the report.** No rule can see a guess added to a stated note, such as "Wear orange, bring a hat", or judge an idea. Missed notes are listed on their own and don't count as missed events.

For duplicates, a model must never merge two different events or drop a real one, and must miss no more duplicates than the live model.

## Add a model

Copy an entry in `evals/models.yml`, then change its name, model id and settings. The notes at the top of that file explain each one. Nothing else needs changing.

If you make it the live model, move `live: true` to its entry. A spec checks that the live entry matches the app's own model and settings.

## If a date is marked wrong

Check the newsletter first. If it clearly supports the model's date, the answer key is wrong:

1. Correct `key.yml`, and add a line about it under `corrections:`. The report lists those.
2. Run the same command again. Every model is scored with the corrected key, for free.

If the newsletter doesn't support it, the model is wrong. Don't loosen the key or the rule to make a model pass.

## The test newsletters

* **The real test set is on one computer only,** in `working-docs/evals/newsletters/`. The pages are real newsletters rewritten so that they name nobody. They stay out of git, because the dates could still be matched to a school. Keep a private copy.
* **Two made-up ones are in `evals/newsletters/`.** They show the layout and let the command run in a fresh copy of the code, but can't pass a model.
* **Held-back newsletters** (`kind: held_back`) are only used with `--all`. Don't read them or adjust the prompt to suit them. If the prompt changes after a full test, hold back two new ones.

Each newsletter is a folder with `page.html`, `images/` and `key.yml`. The key has the day it came out (`scan_date`), its `kind`, its weekly `routines`, and every dated item under `events`:

| Field | Meaning |
|---|---|
| `title` | What the event is called. `also` lists other fair names. |
| `kind` | `must` for one that families need, `clutter` for one they don't, and `either` when both are fine. |
| `date`, `time` | When it starts. `time` can be a list if the newsletter supports several. |
| `end`, `due` | The last day, if it lasts several, and the date that something must be handed in. |
| `bring` | Words that a stated note on what to bring or wear must include. `[]` accepts any note. Leave it out when the newsletter says nothing. |
| `place` | Tells apart services at different churches at the same time. |
| `or` | Another right date, with its own time, or another right last day. |
| `note` | Why, for whoever reads the key next. |

* **Must have:** school events, parish and Christmas Masses, and the date a parent must hand something in.
* **Clutter:** after-school care activities, donation closing dates, staff meetings, rosters, and steps that need nothing from parents.

Real names must never go in a key, a page or a picture. `AGENTS.md` has the rule.
