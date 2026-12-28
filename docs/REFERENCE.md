# CopperBench reference

Hyphantria CopperBench is a command-line tool that assesses the placement and routing quality of a PCB. It is built to the plan in "Board quality assessor: v1 build plan" (the plan's working name is `pcbq`; the binary is `copperbench`).

**Status: milestone 6 (KiCad and Altium importers).** It reads a Hyphantria project, a KiCad board (KiCad 5 to 10) or an Altium board (`.PcbDoc`) into CopperBench's own board model, works out copper connectivity, infers what each net and part is for, and scores the board against a versioned rubric. All seven categories are measured: power integrity, signal integrity, thermal, placement, DFM margin, routing economy and craft. A category with nothing to score on a board (no clocks, say) drops out, and coverage says how much of the rubric's weight was measured.

## Build and run

Requires Swift 6 (Xcode 26 or a swift.org toolchain). There are no package dependencies. The Hyphantria code the importers use is committed under `Vendor/Hyphantria`, so a clone builds as it is.

```bash
swift build -c release
```

```bash
.build/release/copperbench "path/to/Board.pcbd"
```

```bash
.build/release/copperbench path/to/board.kicad_pcb
```

A KiCad board can be named by its `.kicad_pcb`, its `.kicad_pro`, or the folder that holds the project. The `.kicad_pro` beside the board supplies the design rules and net classes (see [How the KiCad importer reads a board](#how-the-kicad-importer-reads-a-board)).

```bash
.build/release/copperbench path/to/Project.PrjPcb
```

An Altium board can be named by its `.PcbDoc`, its `.PrjPcb`, or the folder that holds one project. A project with several boards needs the `.PcbDoc` named. The `.PcbDoc` carries its own design rules (see [How the Altium importer reads a board](#how-the-altium-importer-reads-a-board)).

The report goes to `<project name>.copperbench.json` in the current directory; `--out <file>` writes it elsewhere and `--out -` writes it to standard output. Run `copperbench --help` for every option.

Assessing is all `copperbench` does with a project, so there is no command word; `copperbench assess <project>` still works.

The summary printed after the run starts with the board score, then the board that was read, the category table, what to fix first and the findings by severity. The table gives each category's weight, its share of the applicable weight, score, coverage, object count, and what it costs the board: the rise in the board score if that category scored 10. On an unfinished board in strict mode the board scores 0 whatever its categories do, so the last column shows what each costs quality instead.

```text
  Category           weight  share  score  coverage  objects    costs board
  Power integrity        20    20%   8.12      100%       97          +0.36
  Signal integrity       20    20%   9.16      100%       32          +0.15
  Thermal                15    15%   8.68      100%       79          +0.18
  Placement              15    15%   7.91      100%      509          +0.31
  DFM margin             15    15%   9.41      100%        8          +0.07
  Routing economy        10    10%   8.35      100%      476          +0.15
  Craft                   5     5%   8.97      100%      460          +0.05
```

Three switches add detail after the summary. They work on the run's own result; no report file is read.

- **`-e`, `--explain`** explains every category. The summary's "Fix first" then lists only completion, since each category lists its own costliest objects.
- **`-c`, `--category <name>`** explains one category, by id or name in any spelling (`thermal`, `"power integrity"`, `dfm-margin`). It can be repeated. A category's explanation shows:
  - how its object scores spread;
  - each metric: objects measured, mean, and what scoring it 10 on every object would add to the category and to the board;
  - up to ten objects that cost the board 0.005 or more, each with what fixing it would add to the board, its score and its worst metric (the three lowest scores when none costs that much); `--all` lists every object. Hierarchical net names are shown without their sheet path (`+5v` for `/Power/+5v`) unless two nets would then read the same; `--object` accepts either.
- **`--object <name>`** explains a part, net or pair, by id (`part:U8`) or name (`U8`, `GND`, `"CANH / CANL"`; a net name also finds its pair), in every category that scores it. It can be repeated. It shows:
  - the object's weight and share of the category;
  - what it costs the category and the board;
  - each metric's value, score, reference and what scoring it 10 would add to the object;
  - its findings with location and pins, and its unrouted connections.

```text
Power integrity  8.92 / 10 · weight 20 of 100 · coverage 100% · costs the board +0.19

  Metric               objects   mean  category   board
  Decoupling path            4   9.09     +0.30   +0.06
  Switching hot loop         1   9.90     +0.01   +0.00
  Rail drop                  3   8.77     +0.73   +0.13

Objects costing the most (rise in the board if fixed, score, worst metric)
   +0.10  net:+5v      7.41  Rail drop 33.9 mV, 1 A (0.5-2A) shared by the loads
   +0.02  part:C10     8.51  Decoupling path 8.95 mm, 4.2 mm to U8.3, 4.8 mm back to ground, 2 vias
```

Gains for categories and objects are the scorer's own. Gains for single metrics are worked out again from the scores with the same power mean, and shown only where that gives back the scored value. An unknown name is reported after the summary, with the names there are, and exits with status 2; the report is still written. `--quiet` cannot be combined with these switches.

In a terminal the output is coloured:

- scores green from 8, yellow from 6, red below;
- major findings red, minor yellow, info dim.

`--color auto|always|never` works on every command. `auto`, the default, colours only a terminal, and not when `NO_COLOR` is set or `TERM` is `dumb`. `always` keeps colour through a pipe, for `less -R`.

The first run also writes `<project name>.copperbench-intent.json` beside the project (beside the `.kicad_pcb` or `.PcbDoc` for a KiCad or Altium board): the design intent it inferred (see [Design intent](#design-intent)). `--intent <file>` puts it elsewhere, and `--no-intent-file` infers intent without reading or writing a file.

### Two scoring modes

A board with unrouted connections cannot be built, so strictly its score is 0. But it is still useful to compare two autorouters that have not finished. `--mode` picks the headline score:

| Mode | Unrouted connections | Board score |
| --- | --- | --- |
| `strict` (default) | Any | 0, with status `incomplete` |
| `partial` | Allowed | quality × completion factor |

In both modes:

- **Quality** is the weighted power mean of the measured categories over the copper that exists.
- **The completion factor** comes from the rubric's curve over the fraction of connections routed. In `2026.12-4` that is 95% routed → 0.45 and 99% → 0.8.
- **Nets that are not fully routed** keep their craft measurements. Their routing-economy metrics cannot be judged, so they lower coverage instead of the score.
- **The report carries both modes' scores** in `score.by_mode`, so one run answers both questions.
- **`--min-score <x>`** exits with status 1 when the headline score is below x.

### Other commands

- `copperbench diff <before.json> <after.json>` compares two reports. It shows both modes' board scores, quality, coverage, unrouted connections and categories, and matches findings by fingerprint (rule, object), so it reports new, resolved and changed findings. It warns when the rubrics differ and notes when the netlists differ. Improvements are green and regressions red.
- `copperbench rubric` prints the built-in rubric. Edit a copy, change its `version`, and pass it with `--rubric <file>`.
- `copperbench intent <project>` infers design intent, merges it with the intent file, writes the file and prints a table by role. `--dry-run` writes nothing; `--explain <net or part>` shows one entry with its evidence and every pad, pin name, pin type and part class behind it.

Exit codes: 0 success; 1 score below `--min-score`; 2 input or usage error; 3 invalid rubric or intent file.

## Design intent

Some rules need to know what a net or part is for: a switching node should be short, a differential pair matched, a decoupling capacitor close to its pin. CopperBench infers this from the design, never from its copper, so every routing of one netlist gets the same intent and routings compare fairly.

| Net role | Inferred from |
| --- | --- |
| `ground` | Name (GND, AGND, VSS…); ground pins on two parts, or on one IC that is not an ESD part |
| `switching_node` | A switching regulator's SW/LX pin with an inductor on the net (0.9), or without one (0.6) |
| `power_rail` | Name (+3V3, VCC_IO, VBAT; not PWR_EN, PWR_BUT or VBAT_SENSE), regulator output pins, supply pins. Never a net with one pad |
| `diff_pair` | The design's own pairing (1.0); names (_P/_N, DP/DM, CANH/CANL) and pins of one part pairing the same way (0.9); one of the two (0.6). +/− pairs only for links such as D+ and TX+, never for terminals such as PACK+ |
| `current_sense` | Sense pins (CSP/CSN, ISENP…) fed through resistors; pairs named for sensing (SNSP/SNSN, ISenA+/ISenA−) |
| `high_current` | A current class of 0.5–2 A or more; the drain and source nets of a power FET |
| `clock` | A crystal or oscillator to an IC (0.9); the name; an oscillator pin on an unnamed net. A part with no class and four pins named as an output (OUT, CLKOUT…), a supply, a ground and an enable or no-connect is taken for an oscillator |
| `high_speed` | USB, Ethernet, HDMI, MIPI, DDR, SDIO, QSPI, PCIe names, without sidebands (CEC, MDIO, LED, nRST) |
| `sensitive_analog` | A regulator's feedback pin, analog input pins, analog names without digital words |
| `signal` | Anything else |

A net takes the first role in that order that any rule found. A role the design declares (Hyphantria net traits, currents, pairs) beats every inferred one, with confidence 1.

Each net also gets a current class (`signal`, `under_0.5A`, `0.5-2A`, `2-5A`, `over_5A`):

- from a declared current;
- from a fuse's rating;
- from a shunt (100 mV across its resistance);
- from regulator and motor-driver outputs, using `Sources/Intent/PartTable.swift`, a short table keyed by part number prefix;
- 0.5–2 A for a rail no rating speaks for when it is a switching regulator's output (the far side of the inductor on its switch pin; the regulator's own rating is a ceiling, so it is not used here), when one connector feeds it through four or more pins in parallel, or when it is USB VBUS at a connector;
- a regulator's input carries what its output does (a switcher's input, one class less);
- any other rail is under 0.5 A, which the power and thermal categories do not score;
- ground takes the largest of the rails and power paths.

Implausible ratings, such as a "750mA" fuse stored as 750 MA, are ignored and noted.

Parts get a role (switching or linear regulator, power FET, motor driver, current-sense resistor, fuse, decoupling, bulk or filter capacitor, crystal, connector). A capacitor from a rail to ground is a bulk capacitor from 10 µF or when polarized, a filter capacitor when a connector's pin on the rail is nearer than any IC pin (it filters what the connector carries), and otherwise a decoupling capacitor. Nothing scores bulk and filter capacitors, or `sensitive_analog` nets, yet; `copperbench intent` marks them "not scored". They also get heat flags: regulators, FETs, drivers and shunts are sources; crystals, electrolytics, references and temperature sensors are sensitive. A temperature sensor's flag has confidence 0.3, because sensors are usually placed on purpose to measure a hot part.

A decoupling capacitor is assigned to the nearest IC pin on its rail, unless:

- a power transistor on the rail is nearer: the capacitor bypasses that power stage;
- no IC pin on the rail is within 25 mm.

Either way it decouples no pin, and the evidence says why.

An "IC pin" belongs to a part whose class is IC (or whose reference is U or IC), or to a part with no class that joins three nets or more and has four pads or more. A part of three pads with no class, such as a regulator called REG1, counts too when it sits between the rail and ground and one of these holds: it has a regulator's pin names (IN, OUT and GND or ADJ), all its pins are typed as active ones, or it comes in a semiconductor package (SOT-23, SC-70, TO-92, DPAK…). Potentiometers, jumpers, resistor networks, and known transistors, diodes and protection parts do not count.

A part whose reference says nothing (X10, BUS1, EXT1) is a connector when its value, part number or footprint names one (header, terminal block, PCI slot, or a connector maker such as Molex or WAGO), or when its pins show it: four pads or more on power and ground that join nothing else, or that are all passive and named by number only. It is then treated like any J or P part: capacitors beside it filter it, its distance from the board edge is scored, and its pins can feed a rail.

### The intent file

`<project>.copperbench-intent.json` holds one entry per net and per part with a role. Each entry has its role, current class, partner, confidence, source, evidence and a fingerprint:

```json
"Net 1": {"role": "switching_node", "current": "0.5-2A", "confidence": 0.9, "source": "rules",
          "evidence": ["switch pin U1.2", "inductor L1.1", "current: default for a switching node"],
          "fingerprint": "5d0c41e7a2b9"}
```

Only your edits change anything: entries with source `rules` are inferred again on every run, so an untouched file gives the same score as `--no-intent-file`. To correct an entry, edit it. You may set `source` to `user`; an edited rule entry is noticed and kept as a user entry anyway. To take a part's role away, delete its `role` or its whole entry; deleting a net's entry makes it a plain signal. A deletion is noticed when the file was written by the same rules for the same netlist, and `copperbench intent` then keeps it as a role-less user entry; the summary lists such parts as "role removed by you". On every run the file is merged with fresh inference:

- **User and AI entries** are kept while their net's pads, or the part's footprint, value, part number and pad nets, are unchanged (the fingerprint). Otherwise they are dropped and listed.
- **Rule entries** are inferred again.
- **Precedence:** sources rank user > ai > rules.
- **A hand-written entry** needs only `role`; it defaults to source `user` and confidence 1.

An assessment writes the file only when it is missing; `copperbench intent` rewrites it with the merged result. A file written by older rules is flagged in the summary: its unmarked edits cannot be told from the old rules' conclusions, so mark edits `"source": "user"` and run `copperbench intent` after an update. Entries with confidence below 0.7 are listed by `copperbench intent` and counted in the report: check those first.

### How intent weighs the score

A rubric category may set `object_weights`:

```json
"object_weights": {"by": "net_role", "weights": {"switching_node": 3, "clock": 2}, "default": 1, "times_confidence": true}
```

With it, an object's weight in the category is its importance by role (or by current class, `"by": "current_class"`) times its confidence, so one weak guess cannot sink the board. Findings on such objects say whether they rest on inferred or user-confirmed intent (`inferred_intent`).

`"by": "object_type"` weighs kinds of object instead: the keys are the category's own object types, and the category splits each type's importance among its objects (a part gets 1 ÷ parts, a sheet its share of the parts). The report gives every object its `kind` and its `weight` in the category.

Rubric `2026.12-4`:

- **Power integrity and thermal** weigh objects by current class: 1 for signal and under 0.5 A, 2 for 0.5–2 A, 3 for 2–5 A, 4 over 5 A. A heat source takes the largest class of the nets on its pads when it has none of its own. Decoupling capacitors and heat-sensitive parts take the default, 1.
- **Signal integrity** weighs by net role, times confidence: a differential pair 3 (one object holding both nets), a clock 2, a high-speed net 2.
- **Placement** weighs by object type: ratsnest crossings 4 (split among the parts), congestion 2, sheet clustering 2, connectors 1, crystals 1.
- **DFM margin** weighs by fab rule: clearance 3, pour clearance 2, track width 2, and 1 each for annular ring, hole to copper, hole to hole, copper to edge and copper balance.
- **Routing economy and craft** do not depend on intent.

## Scoring

The rubric file, `rubric/2026.12-4.json`, holds every number that turns measurements into scores:

- the power mean (p = −0.5, floor 0.5);
- the category weights;
- piecewise-linear metric curves;
- metric parameters and targets;
- object weights;
- the completion curve;
- severity bands;
- the via-class thresholds;
- the physical defaults used where the stackup is silent (board 1.6 mm, copper 35 µm, via plating 25 µm);
- the current that stands for each current class in estimates (0.25, 1, 3 and 8 A);
- the fab profile that fills fab rules a board does not declare (see [Fab rules](#fab-rules)).

Older rubric files still load: `2026.12-1.json` and `2026.12-2.json` are kept. Defaults apply for whatever a file leaves out, and categories it has no metrics for are reported as not assessed ("not in this rubric").

The metric curves are calibrated (see [Calibration](#calibration)); the completion curve, category weights and severity bands are not yet. The binary embeds this file; after editing it, run `scripts/embed-rubric.sh rubric/<version>.json`, and the tests fail until you do.

Scores roll up with one rule: metrics → object (a net or a part) → category → board, each a weighted power mean. Each object and category also gets a **gain if fixed**: how much its parent's score rises if it scored 10. The summary's "Fix first" list ranks completion and individual objects by how much fixing them raises the board score. After each object, on the same line, it says what its worst metric measured, and that metric's score out of 10:

```
  +0.19  Placement: crystal:Y101 · Y101.2 is 23.31 mm from U102.72, the IC pin it drives · scores 2.9/10
```

The sentence is the metric's finding when there is one. Otherwise it is the metric's name and value in the rubric's unit, with what the value was measured against. The report's `categories` list each category's metrics with their names and units, so a reader needs no rubric to label them.

Vias are classed before any metric runs. Thermal and plane vias do not count as routing vias.

| Class | Rule |
| --- | --- |
| Thermal | On a heat source's hot pad net, joining another layer, in the pad or within 1 mm of it. Also any via inside a pad of its own net of at least 2 mm² |
| Plane | Touching a pour of its own net |
| Routing | Every other via |

A hot pad is a heat source's pad that the design marks exposed, or that is at least 2 mm². Hyphantria does not mark exposed pads, so on its boards the size decides. On KiCad and Altium boards the importer marks them (see [How the KiCad importer reads a board](#how-the-kicad-importer-reads-a-board)).

| Category | Metric | Measures |
| --- | --- | --- |
| Power integrity | `decap_path` | Copper path from a decoupling capacitor's rail pad to its IC (whichever of the IC's pins on the rail is nearest along the copper), plus from its ground pad back to that IC's nearest ground pin, mm |
| | `hot_loop_area` | Area enclosed by a buck's input loop: power input pin → input capacitor → ground pin along the copper, closed across the regulator, mm². The capacitor making the shortest loop is taken |
| | `rail_drop` | Largest estimated drop from a source to a load on a rail or power path of 0.5 A or more, mV |
| Thermal | `hot_pad_copper` | Copper joined to a heat source's hot pads within 10 mm, on their layers and the layers their thermal vias reach, ÷ a target for its class (20, 50, 150, 300 mm²) |
| | `thermal_vias` | Conductance of a hot pad's thermal vias ÷ a target for its class (5, 10, 20, 40 mW/K). Surface-mount parts with three or more pads whose own layer has less copper than the copper target |
| | `temperature_rise` | Hottest track run or via on a power net's current paths, °C |
| | `heat_spacing` | Gap between a heat source's copper and the nearest other heat source's, mm. Sources of 0.5 A or more |
| | `heat_distance` | Gap between a heat-sensitive part's copper and the nearest heat source's, mm |
| Signal integrity | `unreferenced` | Track length of a clock, high-speed or pair net (both nets of a pair together) with no ground or power pour on a copper layer next to it, in 0.5 mm steps, mm |
| | `return_via` | For a layer change whose layers share no plane next to both: the distance to the nearest ground via or ground through-hole pad. The worst via of the object, mm |
| | `skew` | Difference in routed length between the two nets of a pair, mm |
| | `uncoupled` | Length of a pair net with no partner track beside it on its layer (within 0.3 mm or two track widths, edge to edge). The larger of the two nets, mm |
| | `stub` | The longest branch off the path between the net's two farthest pads, or the longest via barrel past the layers the net uses, mm. Nets of two pads with no vias have none |
| | `width_changes` | Points where the net's tracks meet on one layer with different widths, more than 1 mm from its pads (closer is a neck-down) |
| Placement | `crossings` | A part's ratsnest lines (each net's minimum spanning tree, ground and power rails left out) crossing other nets' lines, per line |
| | `congestion` | 95th percentile over the board's 2.5 mm cells of routing demand over capacity. Demand is each net's estimated length spread over the box of its pads; capacity is routing layers × cell area ÷ the preferred track pitch. Plane layers are not routing layers |
| | `clustering` | For each part on a schematic sheet, the share of its five nearest parts on the same sheet, averaged over the sheet, %. Connectors, test points, mechanical parts and decoupling capacitors are left out; boards with fewer than two sheets of three parts are not assessed |
| | `edge_distance` | Distance from a connector's pads to the nearest board edge, mm |
| | `crystal_distance` | Distance from a crystal's pads, or an oscillator's output, to the IC pin it drives (directly or through a series resistor or ferrite), the farther pad, mm |
| DFM margin | `slack_p5` | Per fab rule: the 5th percentile of the measured size over the rule, capped at 4 |
| | `near_rule` | Per fab rule: share of the same measurements within 10% of the rule, %; half weight |
| | `margin` | Clearance and track width only: the median size over the rule, so copper kept wider and further apart than the rule asks scores higher |
| | `copper_balance` | Copper area of the lighter layer of a mirrored layer pair as a share of the heavier, the worst pair, % |
| Routing economy | `detour` | Routed length ÷ an octilinear minimum spanning tree of the net's pads. Only fully routed nets without pours whose estimate is at least 1 mm |
| | `excess_vias` | Routing vias beyond the layer changes the pads force, per connection |
| Craft | `acute_angles` | Corners and T-junctions with an inside angle under 90°: acid traps |
| | `off_45` | Share of straight track length not at a multiple of 45° |
| | `jogs` | Sideways steps of less than one track width between parallel runs: snapping debris |
| | `pad_entries` | Share of pad exits that are not out of a short end, or off-centre (more than 25% of the pad's width from its centre line). On parts with three or more pads, an elongated pad must be left within 10° of its long axis and a square pad within 10° of either axis. Two-pad parts, round pads and the first and last pad of a row of three or more may be left in any direction. Off-centre counts on every pad |
| | `dangling` | Track ends that touch nothing else of their net |

Geometry inside the net's own pads is ignored by craft. Findings are written for every metric scoring below 7. Severity comes from the score: below 3 major, below 6 minor, otherwise info. Unrouted nets always get a major `completion.unrouted` finding.

### How power and thermal are estimated

These are geometric estimates from the copper, not simulation.

**The copper graph.** Each net becomes a graph:

- track pieces are chains of edges, split wherever another track ends or a via sits along them;
- vias and plated pads are one node per layer, joined through the barrel (its length is the layer span; its resistance comes from the plating);
- pads are entered at their centre;
- anything that touches a pour island reaches anything else touching it in one straight line. Holes and necks in the pour are ignored.

Path lengths count tracks, via heights and those straight lines. Resistance uses the sheet resistance of each layer's copper for tracks, and spreading resistance, (R□/π)·ln(1 + d/a), across pours.

**Current.** Each power net carries its class current (rubric `class_currents_A`):

- Sources are regulator outputs, inductors, fuses, shunts, power FETs and batteries; connectors when nothing else feeds the net.
- Loads are ICs, motor drivers, regulator inputs, and connectors when something else feeds the net. A pin the design types as a signal (input, output, open drain) draws nothing.
- Each load part draws an equal share. Current runs from the nearest source along the least-resistance path, and adds up where paths share copper.

`rail_drop` is the largest drop that gives.

**Temperature rise.**

- A track run goes from pad, via, pour or branch to the next. It gets IPC-2221's rise for its width, capped by the conduction limit along its length, I²ρL²/(8kA²). A short neck between large copper features can lose substantial heat through its ends. The cap accounts approximately for that, where IPC-2221 alone, which ignores length, tends to overstate the rise. The rise still grows as the neck gets thinner.
- A via uses IPC-2221 on its barrel, as via current calculators do. Vias within 1.5 mm of each other that join the same layers share the current.

**Board physics.** Copper and dielectric thicknesses come from the board's stackup. One dielectric without a thickness, typically the core, takes what the board thickness leaves for it. Anything else the stackup does not give comes from the rubric's defaults, or inner layers are spread evenly. The report lists every such assumption under `score.assumptions`, and the summary prints them on an "Assumed" line.

**Not measured yet:**

- necks in planes on high-current paths;
- the output-side hot loop of boosts;
- controllers with external switches.

These hot loops are reported as not assessable, with the reason.

**Signal integrity** uses the same geometry. A plane is a ground or power-rail pour; a track is referenced where such a pour lies under it on an adjacent copper layer. A via moves the return current when the layers it joins for the net share no plane next to both; then a ground via (or ground through-hole pad) should be near. Skew, coupling and stubs need the nets fully routed; otherwise they lower coverage.

### Fab rules

DFM margin measures the copper against the board's fab rules, one object per rule:

| Rule | Measured |
| --- | --- |
| `clearance` | Track to the tracks, vias, pads and other copper of other nets, along the track; vias and pads likewise. The larger of the two nets' class rules applies |
| `pour_clearance` | Track, via and pad to other nets' pours, apart from routed clearance because a pour's clearance is chosen by the designer |
| `track_width` | Track width against the net's class rule, along the track |
| `annular_ring` | Copper around each plated hole, except vias in a pour or big pad of their own net |
| `hole_to_copper` | Hole edge to other nets' copper |
| `hole_to_hole` | Hole edge to hole edge |
| `copper_to_edge` | Tracks, vias and pads to the board outline. Pours are left out: Hyphantria, KiCad and Altium pull them back by exactly the rule |
| `copper_balance` | Copper area of mirrored layer pairs |

Declared rules are used as given: Hyphantria's design rules and net classes give clearance, width, drill, annular ring, hole spacing and copper to edge. KiCad's project rules and net classes give the same and hole to copper too (see [How the KiCad importer reads a board](#how-the-kicad-importer-reads-a-board)). Altium's enabled rules give clearance, width, drill, annular ring, hole spacing and copper to edge (see [How the Altium importer reads a board](#how-the-altium-importer-reads-a-board)). The rubric's fab profile fills any rule the board does not declare, and the report lists each filled rule under `score.assumptions`. The default profile, `generic-fine`, has clearance 0.1, track 0.1, hole to copper 0.2, annular ring 0.1, hole to hole 0.4 and copper to edge 0.2 mm. Hyphantria and Altium declare no hole-to-copper rule, so on their boards that rule always comes from the profile.

A differential pair's gap and width are impedance targets, often under the general rules on purpose, so the gap between a pair's two nets and the pair's track width are left to signal integrity.

The `margin` curve puts copper at the rule at 5 and rises as it gets more generous (1.5× the rule scores 8.3, 2× scores 9.5): a board that only just meets its rules is legal but leaves the fab no room.

### Calibration

`2026.12-1` was calibrated on 2026-12-11 against six hand-routed Hyphantria boards, with the aim that competent hand routing scores 8 to 9. Each curve is 10 at the theoretical bound and gives the reference boards' 95th-percentile value a score between 5 and 7 (dangling ends excepted: the reference boards almost never have them).

| Board | Routed by | Quality | Strict | Partial |
| --- | --- | --- | --- | --- |
| BMS-human | Hand (reference) | 8.70 | 8.70 | 8.70 |
| LetterBox | Hand (reference) | 8.67 | 8.67 | 8.67 |
| MotorControl | Hand (reference) | 8.62 | 8.62 | 8.62 |
| RCB-STM | Hand (reference) | 8.16 | 8.16 | 8.16 |
| RegulatorBoard | Hand (reference) | 9.16 | 9.16 | 9.16 |
| camera | Hand (reference) | 9.15 | 9.15 | 9.15 |
| BMS | Hyphantria autorouter, unfinished | 7.99 | 0 | 3.56 |
| Cam7 | Same part count as camera, other routing | 8.29 | 8.29 | 8.29 |
| Motor Control | Same part count as MotorControl, other routing | 8.55 | 8.55 | 8.55 |
| Motor Control before 12V repair | The same, unfinished | 8.55 | 0 | 6.71 |
| RCB | A different board from RCB-STM | 8.92 | 8.92 | 8.92 |

Each hand-routed board outranks the other routing of the same design. RCB-STM is the lowest reference board, on detour first and dangling track ends second. Its 20 dangling ends come from its Teensy module: the module's placed footprint is not one of its package's footprints, so Hyphantria gives the module no pads, and the tracks to its pins end in bare board. The report's notes name the module.

`2026.12-2` keeps those curves and adds power integrity and thermal, calibrated on the same boards on 2026-12-11. The decoupling path curve gives the reference boards' 95th-percentile value 5.5, as above. Rail drop, temperature rise, hot loops and hot-pad copper are good on every reference board, so those curves are set where the estimate starts to matter (10 mV of drop, 10 °C of rise, 10 mm² of loop, the copper target) rather than at the boards' spread.

| Board | Routed by | Quality | Strict | Partial |
| --- | --- | --- | --- | --- |
| BMS-human | Hand (reference) | 8.63 | 8.63 | 8.63 |
| LetterBox | Hand (reference) | 8.95 | 8.95 | 8.95 |
| MotorControl | Hand (reference) | 8.47 | 8.47 | 8.47 |
| RCB-STM | Hand (reference) | 8.68 | 8.68 | 8.68 |
| RegulatorBoard | Hand (reference) | 9.12 | 9.12 | 9.12 |
| camera | Hand (reference) | 8.85 | 8.85 | 8.85 |
| BMS | Hyphantria autorouter, unfinished | 6.12 | 0 | 2.73 |
| Cam7 | Same part count as camera, other routing | 8.36 | 8.36 | 8.36 |
| Motor Control | Same part count as MotorControl, other routing | 8.43 | 8.43 | 8.43 |
| Motor Control before 12V repair | The same, unfinished | 8.47 | 0 | 6.65 |
| RCB | A different board from RCB-STM | 9.10 | 9.10 | 9.10 |

The autorouted BMS falls from 7.99 to 6.12, mostly on two power findings. Its 8 A charge net CHRG+ runs through 12 mm of 0.18 mm track: an estimated 167 mV drop and a rise of over 300 °C. The hand-routed BMS carries the same net in pours, with a 1 mV drop.

`2026.12-3` keeps those curves and adds signal integrity, placement and DFM margin, calibrated on the same boards on 2026-12-11:

- **Signal integrity:** each curve gives the reference boards' 95th-percentile value a score between 5.7 and 6.8 (7.6 mm to a return via, 4.4 mm of skew, 6.1 mm of stub, 27.5 mm uncoupled, 31 mm unreferenced).
- **Placement:** crossings and connector distance follow the same method (13.7 crossings per line and 29 mm score about 5.6 and 5.9). Congestion is about 0.2 on every reference board, so its curve is physical: demand at capacity scores 5. Crystal distance is physical too: 5 mm scores 8.5 and 10 mm 6.5; the reference boards' crystals are within 5.2 mm.
- **DFM margin:** copper exactly at a rule scores 5, and anything under it falls to 0 at 80% of the rule. `margin` scores 5 at the rule and 10 at three times it, so copper kept wider and further apart than the rules raises the score.

`2026.12-4` changes DFM margin only: `near_rule` counts half as much as the other metrics, and plane and thermal vias, sunk in copper of their own net, are left out of the annular ring.

| Board | Routed by | Quality | Strict | Partial |
| --- | --- | --- | --- | --- |
| BMS-human | Hand (reference) | 7.99 | 7.99 | 7.99 |
| LetterBox | Hand (reference) | 8.68 | 8.68 | 8.68 |
| MotorControl | Hand (reference) | 8.67 | 8.67 | 8.67 |
| RCB-STM | Hand (reference) | 8.85 | 8.85 | 8.85 |
| RegulatorBoard | Hand (reference) | 8.76 | 8.76 | 8.76 |
| camera | Hand (reference) | 8.91 | 8.91 | 8.91 |
| BMS | Hyphantria autorouter, unfinished | 6.23 | 0 | 2.78 |
| Cam7 | Same part count as camera, other routing | 8.39 | 8.39 | 8.39 |
| Motor Control | Same part count as MotorControl, other routing | 8.61 | 8.61 | 8.61 |
| Motor Control before 12V repair | The same, unfinished | 8.63 | 0 | 6.78 |
| RCB | A different board from RCB-STM | 8.53 | 8.53 | 8.53 |

Each hand-routed board still outranks the other routing of its design. BMS-human lands just under 8 on signal integrity (6.63). Its USB pair D_N / D_P runs about 260 mm per net; 176 mm of the pair's 524 mm of track has no plane on a layer next to it, and the two nets differ by 8.2 mm. That is a real weakness of the routing, so the curves were not loosened to lift the board over 8. RCB loses most of its DFM margin on copper balance: In1 is a plane (4606 mm²) and In2 carries 540 mm².

To check a rubric change against the same boards:

```bash
scripts/assess-all.sh ref.txt out/ref
scripts/assess-all.sh other.txt out/other
python3 -I scripts/metric-stats.py --ref out/ref/*.json --other out/other/*.json --rubric rubric/<candidate>.json
```

`ref.txt` lists the hand-routed boards and `other.txt` the boards to compare, one board path per line (`ls -d <folder>/*.pcbd` makes one).

`metric-stats.py` prints each metric's spread per set (share at the best value, percentiles, mean score) and every board's scores. With `--rubric` it scores the saved metric values again with another rubric's curves, so trying curves needs no new assess run. A change of metric parameters still does.

## Layout

| Path | What it is |
| --- | --- |
| `Sources/BoardModel` | Tool-neutral board model (integer nanometres, design names), geometry, copper connectivity |
| `Sources/ImportHyphantria` | Hyphantria `.pcbd` → board model; the only code that uses Hyphantria types |
| `Sources/ImportKiCad` | KiCad `.kicad_pcb` and `.kicad_pro` → board model, with its own s-expression reader |
| `Sources/ImportAltium` | Altium `.PcbDoc` and `.PrjPcb` → board model, with a compound file and record reader adapted from Hyphantria |
| `Sources/Intent` | Design intent: rule inference, the part table, the intent file and its merge |
| `Sources/Scoring` | Rubric loader, curves, power mean, via classes, the copper graph and current model, the metrics, the two modes, object weights |
| `Sources/Report` | Report builder, terminal summary and its category explanations, intent table and `diff`, all rendered from the report JSON |
| `Sources/CopperJSON` | Byte-stable JSON writer and a reader for reports and rubrics |
| `rubric/` | Versioned rubric files; the default one is embedded into the binary |
| `Sources/Assess` | The assessment pipeline shared by the CLI and the tests |
| `Sources/CopperHash` | SHA-256, so Linux needs no crypto package |
| `Sources/copperbench` | The command-line entry point |
| `Vendor/Hyphantria` | Hyphantria code copied from a pinned commit and trimmed to what CopperBench uses, see its [README](../Vendor/Hyphantria/README.md) |
| `scripts/prune-vendor` | The index-store tools `sync-hyphantria.sh` uses to trim that copy |

## How the Hyphantria importer reads a board

- It reads `project.yaml` and the five documents it names; models and PDFs are ignored.
- Repeated schematic sheets are expanded with Hyphantria's `resolvedSheetHierarchy()`, the same physical project the PCB editor shows. Without this, half the pours on hierarchical boards name nets that do not exist.
- Pours are computed with Hyphantria's pour engine. A polygon Hyphantria considers invalid is left out, with a note in the report, rather than failing the whole board.
- Pad nets come from Hyphantria's `PCBConnectivity.pads`, and pad copper from `PCBRouting.copperShapes`.
- Track points closer than 10 nm are merged; tracks shorter than that are kept as zero-length stubs. Both are counted in the report's notes.
- A part whose placed footprint is not one of its package's footprints gets no pads, as in Hyphantria. The report's notes name such parts, since tracks to them count as dangling.
- Unrouted connections are counted by CopperBench's own connectivity pass. A net whose pads fall into k separate copper groups needs k − 1 connections. The board tests check this count against Hyphantria's ratsnest.

## How the KiCad importer reads a board

The importer reads the `.kicad_pcb` itself, KiCad 5 (file version 20171130) to KiCad 10, and the `.kicad_pro` beside it. It does not convert through Hyphantria, so the copper scored is the copper in the file.

- **Zones.** Zone copper is KiCad's saved fill (`filled_polygon`), as KiCad last poured it. Nothing is poured again, so refill zones before assessing a board that changed since. KiCad saves each fill as one outline joined to its holes by cuts; the importer separates outline and holes again.
- **KiCad 5 fills.** KiCad 5 saves a fill as the centre line of a stroke the zone's minimum width wide, so those fills are grown by half that width, as KiCad draws them.
- **Teardrops.** KiCad saves teardrops as zones. They are read as track copper, not as pours.
- **Keepouts.** Rule areas (keepouts) are left out.
- **Footprints and pads.** Footprints become parts, placed and turned as in KiCad (angles counter-clockwise on screen, y down). Reference, value, MPN, manufacturer and schematic sheet come from the footprint's fields. A footprint without pads (a logo) is not a part.
- **Pad copper.** Pads carry their copper on each layer they name (`*.Cu` is every copper layer). Shapes: circle, rect, oval, roundrect, chamfered rect, trapezoid, and custom primitives.
- **Pin data.** A pad's `pinfunction` and `pintype` give the pin name and electrical type.
- **Exposed pads.** A pad is marked exposed if:
  - KiCad marks it a heatsink pad;
  - it is numbered or named EP; or
  - it is the large pad at the middle of a part with at least five pads.
- **Tracks and vias.** Arcs are drawn as chords within 5 µm of the arc. Blind and buried vias span only their layers. Via tenting is the via's own setting, else the board's.
- **Nets.** Nets are read by number up to KiCad 9 and by name in KiCad 10. Net classes are assigned by name or by `*`/`?` pattern; other nets are Default.
- **Rules (KiCad 6 and later).** They come from the project's `board.design_settings.rules`:
  - Clearance is the larger of `min_clearance` and the Default class clearance.
  - Track width's minimum is `min_track_width`, and its preferred width is the Default class width. A class's track width is a preferred width, not a minimum, as in KiCad's DRC.
  - Annular ring, hole to hole, hole to copper, drill and copper to edge come from their `min_*` rules.
  - A copper-to-edge rule under 0.05 mm is KiCad's placeholder, so the profile's rule is used instead, with a note.
- **Rules (KiCad 5).** They come from the board's net classes and `setup`.
- **Not read.** Custom rules (`.kicad_dru`), copper text and the schematic are not read. The PCB already carries sheets, fields and pin types, and the report's notes say what was left out.

There is no KiCad DRC to check the importer against (no `kicad-cli` here). Instead, the routed KiCad demo boards from KiCad 8.99 to 10 read with no unrouted connections. The unrouted demo reads 141 connections short. Pad counts, via counts and total track length agree with an independent reading of the files (track length to 0.2 mm in 35 m, the arcs being chords).

Scores of the KiCad demo boards and one KiCad 5 HDI board, rubric 2026.12-3:

| Board | KiCad | Score (strict) | Quality |
| --- | --- | --- | --- |
| multichannel_mixer | 9.0 | 8.30 | 8.30 |
| complex_hierarchy | 9.0 | 8.18 | 8.18 |
| StickHub | 9.99 | 7.86 | 7.86 |
| CM5IO | 9.0 | 7.83 | 7.83 |
| kit-dev-coldfire-xilinx_5213 | 9.0 | 7.40 | 7.40 |
| video | 9.0 | 7.31 | 7.31 |
| pic_programmer | 10.0 | 7.10 | 7.10 |
| multichannel_mixer-unrouted | 8.99 | 0 (29.5% routed) | 8.70 |
| protectionBoard (KiCad 5, blind vias) | 5.1.7 | 0 (10 connections unrouted) | 7.58 |

Most demo boards land a little under the 8 to 9 that competent hand routing is calibrated for. The scores drop mainly where boards route at exactly their declared minimum (DFM margin), where decoupling paths are long (power integrity) and where clocks and pairs lack reference planes (signal integrity). The rubric was not changed for them.

## How the Altium importer reads a board

The importer reads the `.PcbDoc` itself, a compound file of property and binary streams. It does not convert through Hyphantria, though its compound file and record readers are adapted from Hyphantria's Altium importer.

- **Layer stack.** Copper layers, internal planes and dielectrics come from the board's layer stack (Altium 19 and later), or from the older chain of layer links.
- **Pours.** Pour copper is Altium's saved pour: solid regions, or the tracks and arcs of a hatched pour. Nothing is poured again, so repour before assessing a board changed since. A shelved pour, or a pour of a net with no saved copper, is named in the report's notes.
- **Internal planes.** Altium does not save plane copper, so the importer draws it:
  - a plane covers the board, or each of its split-plane regions, less the plane's pullback;
  - holes of other nets clear it by the plane clearance rule (0.5 mm when there is none), vias by their pad plus the clearance rule if that is larger;
  - split lines and other copper drawn on the plane are voids;
  - a through-hole pad of the plane's net joins it, as a direct connection (thermal relief spokes are not drawn).
- **Components and pads.** Components become parts. The reference is the designator text, the value is the part's description (else its comment), the MPN is its library reference and the sheet is its hierarchical path. Resistance, capacitance and inductance are read from the description ("RES SMD 8.2M OHM"). A component without copper pads (a logo) is not a part.
- **Pad copper.** Pads carry their copper on each layer: round, rectangular, octagonal, rounded-rectangle and custom-shaped pads, with full-stack sizes and hole offsets. An unplated hole keeps only copper larger than the hole. Pads outside components are read as plated holes or copper lands.
- **Exposed pads.** A pad is marked exposed if it is named EP, EPAD, PAD or TAB, or it is the large pad at the middle of a part with at least five pads.
- **Tracks and vias.** Arcs are drawn as chords within 5 µm of the arc. Blind and buried vias span only their layers, and tenting is read per via. Footprint copper, fills and free regions are read as copper artwork with their nets.
- **Nets.** Net classes come from the board's net classes.
- **Rules.** Enabled rules apply, in priority order:
  - a board-wide rule (scope All) sets clearance, width, hole size, annular ring, hole spacing and copper to edge;
  - clearance and width rules scoped to nets or net classes become net classes;
  - a clearance or width rule with another scope (a layer, a component, a query) cannot be placed on nets. When it allows less than the board-wide rule, it lowers the board's minimum, and the board-wide value becomes the preferred one, with a note.
- **Not read.** Copper text, keepouts, rooms and the schematic are not read. The report's notes say what was left out.

Every one of 44 Altium boards read without error. Routed boards read with no unrouted connections, except where the copper itself leaves a net open:
- Dock has seven GND pads with no copper to them;
- a copy of BMS has its PACK+ pour shelved, which accounts for 11 of its 14 open connections (the other 3 are on GND);
- a battery lid has 18 mounting holes on one net with no copper between them.

Five of the boards are the originals of Hyphantria projects in the calibration set. Scores, strict, rubric 2026.12-3:

| Board | Altium | Hyphantria copy |
| --- | --- | --- |
| LetterBox | 8.77 | 8.68 |
| MotorControl | 8.58 | 8.67 |
| RCB-STM | 8.75 | 8.85 |
| BMS (hand-routed) | 8.29 | 7.99 |
| camera | 8.00 | 8.91 |

DFM margin differs most, because each copy carries rules edited in Hyphantria. The camera board scores lower on power integrity because Altium's part descriptions show its LED driver nets carry high current, which the Hyphantria copy does not say.

## Tests

```bash
swift test -c release
```

Unit tests cover:

- SHA-256, JSON reading and writing, and natural ordering;
- hand-built connectivity cases;
- the plan's worked aggregation values (9.00, 4.59, 7.44, 4.16; gain if fixed 4.60);
- rubric validation;
- both modes;
- each metric on hand-drawn tracks;
- power and thermal metrics on hand-built boards with stated intent: a buck with an 8 mm² hot loop, a decoupling path through two vias and a pour, rail drop and temperature rise on a known track, a short neck, hot-pad copper, thermal vias and their reach, spacing and distance;
- signal integrity on hand-built boards: a clock over a 4 mm plane gap, a return via 3 mm away when the reference plane changes (and none needed when it does not), a pair with 10 mm of skew and 14 mm uncoupled, a branch stub and a via barrel stub, width changes with a neck-down at the pad;
- placement: a ratsnest crossing, congestion against capacity, a part away from its sheet, a connector 2 mm from the edge, a crystal and a pin-detected oscillator behind a series resistor;
- DFM margin: clearance at the rule and at twice the rule, pour clearance, pair gaps and widths left out, ring, hole spacing and hole to copper, copper to edge beside a pour, copper balance, rules from the profile;
- the oscillator intent rule, and older rubrics leaving the new categories not assessed;
- `diff`;
- the category table and its costs, and costs on quality for an unfinished strict board;
- the explanations:
  - every assessed category with no names;
  - a category found by any spelling, whose metric gain matches the gain of the one object it hurts;
  - an object by id or name in each category, with metrics, findings and unrouted connections;
  - the names offered when a name is unknown;
- the summary's layout (score first, the product name) and that colour adds nothing but escape codes to the summary, `diff`, the explanations and the intent table;
- the KiCad importer on small KiCad 9 and KiCad 5 boards written in the test:
  - the s-expression reader;
  - footprints and pads, turned and on the bottom;
  - tracks, arcs and vias;
  - a fractured fill with a hole, and a KiCad 5 fill grown by its stroke;
  - the outline, including a KiCad 5 arc;
  - stackup, rules, net class patterns and KiCad 10 net names;
  - finding the board from a project or a folder.
- the Altium importer on a small `.PcbDoc` written in the test, as a compound file of Altium streams:
  - property records, `%UTF8%` values, units and polygon names;
  - the layer stack (current and older), parts, pads, nets and net classes;
  - board-wide, net-class and component-scoped rules;
  - tracks, a via, a pour, and an internal plane with its pullback, anti-pads and plane connection;
  - finding the board from a project, a folder or the `.PcbDoc`, and assessing it.

Board tests run on the private boards listed in `Tests/boards.local.txt` (git-ignored). The file has one path per line: a Hyphantria `.pcbd` folder, a KiCad `.kicad_pcb`, or an Altium `.PcbDoc` or `.PrjPcb`. They check:

- the unrouted count against Hyphantria's own ratsnest (Hyphantria boards);
- that two runs give byte-identical reports;
- that the hand-routed BMS outranks the unfinished autorouted BMS, and that the latter scores 0 in strict mode;
- each report against its reviewed copy in `Tests/Golden/private/`, named by the board's file, with its folder's name too for Altium boards.

After a deliberate change, review the new reports and run `COPPERBENCH_UPDATE_GOLDEN=1 swift test -c release --filter BoardTests` to accept them.

## Linux

The code avoids Apple-only APIs, and the copied Hyphantria code is patched to do the same. Linux builds have not been run yet. Building them needs a swift.org toolchain with the Static Linux SDK (`swift build -c release --swift-sdk <aarch64|x86_64>-swift-linux-musl`), or a Linux container or CI runner to also run the tests.
