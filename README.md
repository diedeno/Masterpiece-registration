# Masterpiece registration (MuseScore plugin)

![status: work in progress](https://img.shields.io/badge/status-0.9.2-orange)
![license: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)

A MuseScore 4 plugin that writes the **registration** (which organ stops are on) of a
[Masterpiece Organ](https://masterpieceorgan.com/) into a score, so MuseScore can play a
pipe organ through Masterpiece with registration changes.

Masterpiece ([source](https://github.com/bonninr/masterpiece)) plays GrandOrgue, Hauptwerk and
jOrgan organs and can be switched with MIDI notes. This plugin is an independent tool for it and is
not part of Masterpiece itself.



![screenshot](MP-reg.png)

## How it works

In Masterpiece's MIDI map (`.mpmidi`) every stop, coupler and tremulant has an **ON note**, and
one shared note (C-1) switches **everything off**. A registration is written in the score
as one chord:

> cancel note + the ON note of every stop that is on

Masterpiece receives the cancel note first (MuseScore sends the notes of a chord in pitch order),
so every chord is a complete registration. You never have to write "stop OFF" notes.

The plugin only needs two files per organ: the MIDI map and the organ definition. The definition is
used for the **names** of the stops and for their **divisions**; nothing is hard-coded for a
particular organ.

## Requirements

- MuseScore 4 (developed and tested on Linux)
- Masterpiece Organ, with a MIDI map for the organ (`~/.config/Masterpiece/midi/*.mpmidi`)
- A **registration staff** in your score that sends its notes to Masterpiece on the channel of the
  map (16 in the maps the plugin was tested with). Making that staff is outside the plugin: use a
  custom instrument or a template. MuseScore itself sends everything on MIDI channel 1, so the
  channel has to be set outside the score: on Linux,
  [MuseScore JACK Bridge](https://github.com/diedeno/MuseScoreJACKBridge) has a channel selector
  that you set to 16 for that staff (one bridge instance per staff, each connected to Masterpiece
  through JACK).

## Install

1. Copy `masterpiece-registration.qml` and `masterpiece-registration.png` (the picture shown in the plugin list) to `Documents/MuseScore4/Plugins/`.
2. In MuseScore: **Home > Plugins**, enable *Masterpiece registration* (restart MuseScore if it
   is not listed).
3. Start it from **Plugins > Composing/arranging tools**.

## Use

**Add an organ (once per organ).** Press *Add organ...*, browse for the two files, and *Save organ*:

| File | Where to find it |
|---|---|
| MIDI map | `~/.config/Masterpiece/midi/<organ>.mpmidi` |
| Organ definition | `~/.config/Masterpiece/Packaged/<id>/OrganDefinitions/` (Hauptwerk), the `.organ` file (GrandOrgue: Masterpiece reads it from the folder where you unpacked the organ, so it can be anywhere), or for jOrgan the `organ.xml` that Masterpiece makes from the `.disposition`, in `~/.config/Masterpiece/jOrgan/<name>-<id>/organ.xml` |

The name is taken from the definition, and you can change it. The plugin remembers the list and the
last organ used. You can switch organs from the dropdown at the top.

**Write a registration.**

1. Tick the stops you want ON in the panel (one row per division; couplers and tremulants sit in
   their division, or in a last row when the organ does not say).
2. Select a rest on the registration staff, at the point where the registration changes.
3. Press **Insert registration**.

**Change a registration.** Select a note of an existing registration chord and press
**Read at cursor**: the stops of that chord are ticked. Change them, then press *Insert
registration* again to replace the chord. Only chords made entirely of this organ's keyswitch notes
are replaced, so a melody note is never overwritten by accident. Ctrl+Z undoes either action.

**Report.** Select any note or rest on the registration staff and press **Report...**: the plugin
lists every registration on that staff with its measure, grouped by division:

```
M1
   Great: Gedackt 8, Voix Celeste 8
   Pedal: Subbass 16
M32  beat 3
   Great: Gedackt 8, Rohrfloete 4
   Pedal: Subbass 16
```

*Changes only* shows what is added (`+`) and removed (`-`) since the previous registration, and
*Copy* puts the text on the clipboard. Chords that contain anything other than this organ's keyswitch
notes are ignored, so music on the same staff does no harm. A pickup measure that is marked as
irregular is not counted, as in MuseScore.

**Options.**

- *Note value*: length of the registration chord (default 1/16).
- *Display*: **in staff** draws the chord inside the five lines (lowest note lowest) instead of on a
  tower of ledger lines. The pitch does not change, only where the notehead is drawn.
- *View*: **Panel** or **List**. The list shows the technical details (control numbers, notes).

## Supported organ definitions

| Format | Status |
|---|---|
| Hauptwerk (compact form, as installed by Masterpiece) | works; divisions from the stop records |
| GrandOrgue `.organ` | works (the file in the folder where you unpacked the organ); divisions are the manuals; stops that exist twice in a manual (a bass and a treble half) are shown as "(bass)" and "(treble)" |
| jOrgan | via the `organ.xml` that Masterpiece makes in `~/.config/Masterpiece/jOrgan/<name>-<id>/`; the `.disposition` itself is not read |

**Accented letters (Latin-1 files).** Some GrandOrgue `.organ` files are ISO-8859-1 rather than
UTF-8 (Masterpiece accepts both). MuseScore's file reader only gives UTF-8 text, so in such a file
"Rörflöjt" would show as "R?rfl?jt", and the status line says so. Two fixes:

- convert the file once and choose the converted copy in the plugin (Masterpiece does not need it):
  `iconv -f ISO-8859-1 -t UTF-8 old.organ > new.organ`
- or start MuseScore with the environment variable `QML_XHR_ALLOW_FILE_READ=1`; the plugin then
  reads the raw bytes and decodes them like Masterpiece does (UTF-8 if valid, else Latin-1).

Masterpiece numbers the switches of a GrandOrgue organ as stop = 3000 + number, coupler = 4000 +
number, tremulant = 6000 + number; the plugin follows that scheme (see
`src/mp_core/GrandOrgueImport.cpp` in Masterpiece).

## Settings file

The organ list and options are stored in `masterpiece-registration.json` next to the plugin, as
indented JSON. You can edit it by hand (for example to correct a path).

## Limitations

- Only stops, couplers and tremulants that have a note in the MIDI map are shown. Pistons,
  generals, divisionals, enclosures and unison-off are not handled.
- A stop that is not found in the definition is shown in orange with the name of its control.
- The registration is read and written in voice 1 of the selected staff.
- The plugin does not check that the staff plays on the channel of the MIDI map.
- Tested on a small number of organs. If a definition does not resolve its stops, please open an
  issue with the first lines of the definition and of the `.mpmidi`.

## License

Copyright (c) 2026 Diego Denolf (graffesmusic). Developed with the help of Claude (Anthropic).

GNU General Public License, version 3 or later. See <https://www.gnu.org/licenses/>.
