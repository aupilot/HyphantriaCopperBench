# Hyphantria CopperBench

**Gives a PCB layout a score out of 10 for how well it is routed, not just whether it is finished.**

CopperBench is a command-line tool that reads a finished (or half-finished) PCB and scores its placement and routing quality on a 0–10 scale. It covers power integrity, signal integrity, thermal behaviour, manufacturability and plain craftsmanship. It then tells you which fixes will raise the score the most.

It reads **Hyphantria** (`.pcbd`), **KiCad 5–10** (`.kicad_pcb`) and **Altium** (`.PcbDoc`) boards.

## Why

Every EDA tool can tell you whether a board is *complete*: DRC is clean, and the autorouter says 100% routed. None of them tells you whether it is *good*.

Below, there are two layouts of the same schematic. They both pass DRC with zero unrouted connections. In one, a 3 A rail purposely runs down a 0.25 mm track. That board is complete, legal and **bad**.

It gets worse when you compare autorouters. The available benchmarks count only geometry: completion rate, via count, total wire length. None of them looks at signal integrity or thermal behaviour, so the winning router can be the one that cooks a power track or leaves a clock without a return path.

So there was no fair way to compare an autorouter with a human, one AI router with another, or this week's layout with last week's. CopperBench fills that gap:

- **One number per board.** It doesn't change between runs, so you can compare boards or track one over time.
- **Intent comes from the design, not the copper.** A net's role (power rail, clock, diff pair, switch node, feedback…) is worked out from the schematic and its parts. That way every routing of one netlist is judged against the same expectations.
- **The score explains itself.** Every point lost traces back to a net, a part or a fab rule.

## Example: a 3 A rail on a 0.25 mm track

The circuit is a 3 A buck regulator on a 20 × 20 mm, 2-layer board. All of its output current flows along `VOUT` from the regulator to the connector.

<p align="center"><img src="docs/images/schematic.png" width="720" alt="Schematic: TPS82085 buck regulator, feedback divider, input and output capacitors, 5-pin connector"></p>

It was routed twice, with the same parts and placement. Both boards are **100% routed** and use the same number of vias. The only real difference is the `VOUT` track:

<table>
<tr>
<th width="50%">A: wide <code>VOUT</code> track</th>
<th width="50%">B: 0.25 mm <code>VOUT</code> track</th>
</tr>
<tr>
<td><img src="docs/images/board-wide.png" width="100%" alt="Board A with a wide VOUT track"></td>
<td><img src="docs/images/board-thin.png" width="100%" alt="Board B with a thin VOUT track"></td>
</tr>
</table>

Board B has a real problem. A 0.25 mm track carrying 3 A runs hot and loses voltage before the load. Yet a completeness check calls both boards finished, and a geometric benchmark might even prefer B for using less copper.

### What CopperBench found

Board A is included as [`examples/Reg.pcbd`](examples/Reg.pcbd), so you can reproduce its 9.03:

```bash
copperbench examples/Reg.pcbd
```

On board B, CopperBench raises a **major** finding, and the first two **Fix first** items point straight at the track:

- **Thermal, `net:VOUT`:** the hottest copper is a 9.3 mm run of 0.25 mm track carrying 3 A, an estimated **55 °C rise**. Scores 2.8/10; fixing it is worth +1.17 to the board.
- **Power integrity, `net:VOUT`:** an estimated **73 mV drop** to the regulator's output pin. Scores 5.3/10; fixing it is worth +0.62.

![CopperBench output for board B: 7.40](docs/images/score-thin.png)

### How the scores show it

| | A: wide track | B: thin track |
| --- | ---: | ---: |
| **Board score** | **9.03** | **7.40** |
| Power integrity | 8.26 | 6.66 |
| Thermal | 9.71 | **4.81** |
| Placement | 9.84 | 9.84 |
| DFM margin | 8.58 | 8.67 |
| Routing economy | 9.13 | 9.13 |
| Craft | 9.37 | 9.37 |
| Findings | 2 minor · 1 info | **1 major** · 3 minor · 1 info |

The penalty lands exactly where the physics says it should: thermal and power integrity. The categories the track doesn't affect stay put. DFM margin even rates B slightly higher, because a thin track leaves more clearance, so the verdict isn't just "more copper wins".

With the wide track, board A's major finding is gone. What remains is fine-tuning: 25 mV of drop on `VOUT` and some DFM margin.

![CopperBench output for board A: 9.03](docs/images/score-wide.png)

## What it checks

CopperBench scores seven categories. Each is made of metrics measured on individual **objects**: a net, a part, a diff pair or a fab rule. Scores roll up from metric to object, then to category, then to the board. Each step is a **weighted power mean**, which gives weak spots extra influence: with equal weights, one object at 0 among nine at 10 gives 5.5, where a plain average gives 9. A single failure still fades on a big board (among ninety-nine at 10 it gives 9.3), so every weak object also gets its own finding, and **Fix first** ranks what to fix.

Before scoring, CopperBench infers each net's and part's role from the design: power rail, ground, switch node, clock, diff pair, high-speed, current sense, sensitive analog, decoupling cap, heat source and so on. Each net's expected current is inferred as well, from declared ratings, fuses, shunts and regulator outputs. Roles and currents are written to an intent file that you can correct. Important objects weigh more: a 5 A rail counts more than a signal, and a diff pair more than a GPIO.

#### ⚡ Power integrity, weight 20
- **Decoupling path:** copper length from each decoupling cap to its IC's supply pin and back to that IC's ground pin.
- **Hot loop:** area of each buck regulator's input loop (input pin → input cap → ground), the main source of switching noise.
- **Rail drop:** estimated voltage drop from source to load on every rail carrying 0.5 A or more.

#### 〰️ Signal integrity, weight 20
- **Reference plane:** length of clock, high-speed and diff-pair tracks with no ground or power pour on the next layer.
- **Return vias:** at layer changes, the distance to the nearest ground via that carries the return current.
- **Diff pairs:** length mismatch (skew), and length where the two tracks run apart.
- **Stubs:** branches and unused via barrels hanging off a signal's path.
- **Width changes:** impedance steps where a track changes width mid-route.

#### 🔥 Thermal, weight 15
- **Hot-pad copper:** copper spreading heat away from each heat source's exposed pad, against a target for its current class.
- **Thermal vias:** thermal conductance of the vias under each hot pad.
- **Temperature rise:** estimated rise of the hottest track or via on every power path.
- **Heat spacing:** distance between heat sources, and from heat sources to heat-sensitive parts.

#### 🧩 Placement, weight 15
- **Crossings:** how tangled each part's ratsnest is with other nets'.
- **Congestion:** routing demand against capacity across the board.
- **Clustering:** whether parts from the same schematic sheet sit together.
- **Connectors:** distance from connectors to the board edge.
- **Crystals:** distance from a crystal or oscillator to the IC pin it drives.

#### 🏭 DFM margin, weight 15
- **Slack and near-rule:** for each fab rule (clearance, track width, annular ring, hole to copper, hole to hole, copper to edge), how far the tightest 5% of the copper stays above the rule, and how much sits within 10% of it.
- **Margin:** extra credit for clearance and width kept comfortably above the minimum.
- **Copper balance:** copper area on mirrored layer pairs, which affects board warp.

#### 🧭 Routing economy, weight 10
- **Detour:** routed length against the shortest possible route between the net's pads.
- **Excess vias:** vias beyond the layer changes the pads force.

#### ✍️ Craft, weight 5
- **Acute angles:** corners under 90°, where etchant gets trapped (acid traps).
- **Off-45°:** share of track not at a multiple of 45°.
- **Jogs:** tiny sideways steps left by snapping.
- **Pad entries:** tracks leaving a pad off-centre or from its long side.
- **Dangling ends:** track ends that connect to nothing.

A category with nothing to measure (no clocks or pairs, as in the example) drops out, and **coverage** shows how much of the rubric was actually scored. Every curve, weight and threshold lives in a versioned rubric file ([`rubric/2026.12-4.json`](rubric/2026.12-4.json)) that you can copy and adjust. The full metric definitions are in the [reference](docs/REFERENCE.md#scoring).

Unfinished boards score 0 by default (`--mode strict`). Use `--mode partial` to compare two routers that haven't finished yet.

## Advice it gives

CopperBench tells you what to fix next, not just a grade:

- **Fix first:** the changes that would raise the board score most, ranked, each with its measured value and the score it earns.
  `+1.17  Thermal: net:VOUT · VOUT's hottest copper is a 9.3 mm run of 0.25 mm track carrying 3.0 A…`
- **Costs board:** for each category, how much the board score would rise if that category scored 10.
- **Findings:** major, minor or info, each with its net or part, location and pins.
- **Drill down:** `-e` explains every category, `-c thermal` explains one, and `--object U1` or `--object VOUT` shows one part or net in every category that scores it.
- **Before and after:** `copperbench diff before.json after.json` shows new, resolved and changed findings.

Every run also writes a full JSON report. Add `--min-score 8` to fail CI if the board falls below 8.

## Quick start

Requires Swift 6 (Xcode 26 or a swift.org toolchain). There are no package dependencies:

```bash
swift build -c release
```

```bash
.build/release/copperbench path/to/board.pcbd
```

To try it on the regulator from the example above:

```bash
.build/release/copperbench examples/Reg.pcbd
```

Build details for macOS, Linux and Windows are in [COMPILE.md](COMPILE.md). Every option, metric, importer detail and how the rubric was calibrated is in the **[reference](docs/REFERENCE.md)**.

## Part of Hyphantria

CopperBench is part of the **[Hyphantria](https://hyphantria.com)** project. It doesn't depend on Hyphantria boards, though: KiCad and Altium layouts are scored the same way.

Hyphantria is a native Mac app for designing circuit boards, from schematic to manufacturing files. It covers schematic capture, reusable sheets, PCB layout, hand routing and design checks, and it opens existing Altium Designer and KiCad projects. Version history shows what changed in the design between two versions, not just which files are different.

It is built to take over the repetitive parts of the job. AI can create a component's symbol and footprint from a part number or datasheet, and turn a reference design or a scan of a hand-drawn circuit into an editable schematic. Tuners recalculate component values from the design equations when you change a target such as the output voltage. Generic resistors and capacitors can be matched to real manufacturer parts from supplier stock.

Auto Layout places and routes the board together: it tries several starting layouts, routes them, then refines the placement. This runs locally on your Mac. Hyphantria is still in active development, and a preview build is [free to try](https://hyphantria.com/download/). The AI features need your own API account with a provider such as Anthropic or OpenAI.

## License

CopperBench is released under the [GNU Affero General Public License v3.0](LICENSE).
