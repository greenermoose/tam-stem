# P06 — A workshop for designs

**Status** — In progress for Tamlinux 0.9.2. The control panel is done in
source, 0.3.28 ([W66](../work/W66-workshop)). Next: Fred tries the first
graphical workshop, which needs tam-twig
([P17](https://github.com/greenermoose/tam-twig/blob/dev/plans/P17-workshop.md)).

## Goal

Fred can use several designs of the same thing, side by side in time, before
anyone builds the final one. An agent writes the designs.

## How it works

With three displays, one is for prompting an agent, one shows the control
panel, and one is the showcase.

- **The control panel** says what each design is and what to try, changes
  the showcase, and saves a choice and a note for each design.
- **The showcase** is the design itself, running, with sample files and
  sample data. It takes the mouse and the keyboard. Nothing in it changes
  the real desktop.

By default the panel is on the left display, the showcase in the middle and
prompting on the right. The panel's Displays page changes that. With two
displays the panel and prompting share one.

## Where the parts live

- **tam-stem**: `tam-workshop`, the format of a workshop, the guide for
  agents (`src/share/workshops/README`), and later text showcases. A text
  workshop needs only tam-stem.
- **tam-twig**: `tam-workshop-showcase`, which runs a second `tam-pane` on
  the showcase display, and the workshops about the graphical desktop.
- A person's own workshops: `~/.local/share/tamlinux/workshops`. Only
  finished examples ship.

`tam-workshop` runs `tam-workshop-showcase` with one of these. It ends when
the work is done, or fails with the reason on its last line.

    displays                      names from left to right
    show --display NAME FOLDER    show a design
    move --display NAME           move the showcase
    check FOLDER                  say what is wrong with a design
    open --display NAME --return NAME -- COMMAND
                                  a terminal window on a display
    stop

## Steps

1. The control panel, display roles and the format. Done, 0.3.28.
2. The graphical showcase in tam-twig with two dock designs, Today and
   Quiet. Fred tries it before the next step.
3. `Meta` keys inside the showcase, then two more dock designs.
4. The text showcase, with one sample, tested without tam-twig.
5. `tam-balm` puts the panel and the showcase on their own displays on a
   text console.

A choice is a wish. Building it for real is separate work that Fred asks
for.

## Limits

- The graphical showcase copies each picture through memory. Do not judge
  smoothness in it.
- It is one display. A design that depends on several displays cannot be
  judged in it.
