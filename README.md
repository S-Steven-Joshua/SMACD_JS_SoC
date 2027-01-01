# JS-SoC

JS-SoC is a small 32-bit RISC-V microcontroller, taken from SystemVerilog to GDSII with open-source tools and the open IHP SG13G2 130 nm PDK. The processor never stalls for a peripheral: stores go into a queue, and received UART words land in a mailbox.

**Authors:** S Steven Joshua, Aniruddhan S, Dr Annis Fathima

[![reproduce](https://github.com/S-Steven-Joshua/SMACD_JS_SoC/actions/workflows/reproduce.yml/badge.svg)](https://github.com/S-Steven-Joshua/SMACD_JS_SoC/actions/workflows/reproduce.yml)

<img width="600" alt="Final layout of JS-SoC" src="images/Final_GDS_all.png" />

*Final layout with pad ring, seal ring and metal fill, with all layers shown.*

## Results

| Metric | Value |
|---|---|
| Technology | IHP SG13G2, 130 nm |
| Die / core area | 2.56 mm² / 0.752 mm² |
| Standard cells / flip-flops | 27,471 / 3,712 |
| Core utilization | 60.0% |
| Clock | 35 MHz (28.57 ns) |
| Estimated power, typical corner | 0.76 mW |
| Routed wire length | 1.05 m |

| Corner | Setup slack | Hold slack |
|---|---|---|
| Slow, 1.08 V, 125 °C | +4.39 ns | +0.64 ns |
| Typical, 1.20 V, 25 °C | +13.40 ns | +0.31 ns |
| Fast, 1.32 V, −40 °C | +18.60 ns | +0.12 ns |

These are post-layout estimates, not silicon measurements.

## Check status

| Check | Tool | Result |
|---|---|---|
| RTL simulation | Icarus Verilog | 6 of 6 checks passed |
| Store queue limits and boot time, RTL | Icarus Verilog | Match the formulas in the paper, see [Measured limits](#measured-limits) |
| Instruction test, RTL | Icarus Verilog | 5,000 of 5,000 comparisons passed (200 programs with random operands) |
| Setup and hold, 3 corners | OpenROAD | 0 violations |
| Antenna | OpenROAD, KLayout | 0 |
| Metal density, final GDS | KLayout | 0 errors |
| DRC, final GDS | KLayout, IHP rules | **0 errors** |
| LVS, routed layout | Magic, Netgen | **0 errors** |
| Magic DRC, final GDS | Magic | 4,683 reports, see [Known issues](#known-issues) |
| Synthesized netlist simulation | Icarus Verilog | Passed: outputs match RTL in all 24,474 cycles, for 3 flip-flop start states |
| Routed netlist simulation with SDF | Icarus Verilog | Passed: outputs match RTL in all 24,474 cycles, slow and fast corner |
| Equivalence: RTL vs synthesized netlist | Yosys | Not completed: the run stopped without a result, see [Known issues](#known-issues) |
| Equivalence: synthesized vs routed netlist | Yosys | Passed: all 16,335 points proven |

### RTL simulation

`tb/soc_tb.sv` loads a program through the bootloader, sends `deadbeef` to the UART and checks that it comes back:

<img width="600" alt="Terminal output of the RTL simulation with 6 passed checks" src="images/tb/soc_tb_output.png" />

<img width="800" alt="Waveform of the RTL simulation: the word received on rx is sent back on tx" src="images/tb/Simulation_SoC_1.png" />

### Measured limits

`tb/tb_updated_v3.sv` measures the limits of the store queue and the bootloader on the RTL. The output is in `reports/simulation/bounds.txt`.

| Test | Predicted | Measured |
|---|---|---|
| First store lost in a back-to-back burst | 6th | 6th, for PWM and UART |
| Loop with 3 cycles per store | No loss | 0 of 1,000 lost |
| Loop with 2 cycles per store | Loss | 497 of 1,499 lost |
| Boot time for 22 instructions | 179 cycles | 179 cycles |

```bash
iverilog -g2012 -s tb -o bounds.vvp tb/tb_updated_v3.sv src/js_soc/*.sv
vvp bounds.vvp +test=4   # tests 1 to 7
```

## Reproduce the results

On Linux with Git, Python 3 and Docker:

```bash
git clone https://github.com/S-Steven-Joshua/SMACD_JS_SoC.git
cd SMACD_JS_SoC
make reproduce
```

This downloads the LibreLane 3.0.11 image and the needed parts of the IHP PDK at the commit listed under [Tools](#tools). It then repeats these checks and prints PASS or FAIL for each:

| Check | Expected result |
|---|---|
| RTL simulation | 6 of 6 checks |
| Store queue limits, boot time, instruction test | Same output as `reports/simulation/bounds.txt` |
| Synthesized netlist simulation, 3 start states | Same outputs as the RTL in every cycle |
| Checksum of the final GDS | Matches `gds/chip_top.gds.sha256` |
| KLayout density, antenna and DRC on the final GDS | 0 errors |

`make sim` and `make layout` run only one half. `make equiv-routed` repeats the formal proof of the routed netlist, which took 35 minutes on our laptop. Logs are written to `build/`. GitHub Actions runs `make reproduce` after every change, see the badge at the top.

**Not covered by `make reproduce`:**

- **Building the layout again from the RTL.** It took several resumed runs and manual fill steps, see [How the layout was made](#how-the-layout-was-made).
- **LVS, static timing and power.** Their reports are in `reports/`.
- **The routed netlist simulation with SDF delays.** It needs SDF files that are not in this repository yet.

An older revision of the design was also simulated in Vivado, a proprietary tool, as a cross-check. No result in this README depends on it.

## Design

- Single-cycle core with 25 RV32I instructions, 32-word instruction memory and 16-word data memory
- Four-entry store queue in front of an APB bus master
- Eight-word receive mailbox with flags that clear on read
- UART (115.2 kbaud at 35 MHz), PWM and a two-channel timer
- Hardware bootloader with an 8-bit parallel port
- All memories are built from flip-flops, with no SRAM macros

| Address | Access | Function |
|---|---|---|
| `0x40000000`–`0x40000004` | store | UART transmit word |
| `0x40000008` | store | PWM: period [31:16], duty [15:0] |
| `0x4000000C`–`0x40000010` | store | Timer: mode, pulse width, count |
| `0x40000040`–`0x4000005C` | load | Mailbox words 0 to 7 |
| `0x40000060` | load | Mailbox flags |

| Pad | Signal |
|---|---|
| `clk_PAD`, `rst_n_PAD` | Clock, and reset (active low, synchronous) |
| `input_PAD[0]` | UART receive |
| `input_PAD[8:1]`, `input_PAD[9]` | Boot data, boot write |
| `output_PAD[0]` | UART transmit |
| `output_PAD[1]` | Boot ready |
| `output_PAD[4:2]` | Timer channel 2, timer channel 1, PWM |
| Other signal pads | Unused |

### Rules for programmers

- Every branch instruction executes as BEQ. AUIPC and byte and halfword accesses are not supported.
- Send at most **5** peripheral stores back to back. A store to a full queue is lost and can overwrite a data memory word.
- Read the mailbox before 8 more words arrive. There is no overrun flag.
- Registers have no reset, so programs must initialize them.
- Drive reset and the boot port synchronously to the clock.

## Repository layout

| Folder | Contents |
|---|---|
| `src/` | RTL |
| `tb/` | RTL testbenches |
| `Makefile` | `make reproduce` and its parts |
| `verification/` | `reproduce.sh`, `run_gls.sh`, `run_equiv.sh`, `chip_tb.v`, `collect_github.sh` |
| `librelane/` | Flow configuration, constraints, power grid and `fill/` scripts |
| `reports/` | DRC, LVS, antenna, density, timing and simulation reports |
| `netlist/` | Synthesized and routed netlists |
| `gds/` | Final layout, `chip_top.gds.gz` |
| `images/` | Layout and simulation screenshots |

## Tools

| Tool | Version |
|---|---|
| LibreLane | 3.0.11, `ghcr.io/librelane/librelane:3.0.11` |
| Flow template | [ihp-sg13-librelane-template](https://github.com/IHP-GmbH/ihp-sg13-librelane-template) |
| IHP SG13G2 PDK | [IHP-Open-PDK](https://github.com/IHP-GmbH/IHP-Open-PDK) commit `e73adb4045731ddec21634146d536380057f6a26`. In the folders we use, 1,212 of 1,213 files match. We added timing library paths to the other one, as shown below |

**PDK change:** these lines were added at the end of `libs.tech/librelane/sg13g2_stdcell/config.tcl`. They tell LibreLane 3.0.11 which standard-cell timing library to use at each corner. The libraries themselves are unchanged. To repeat the flow, add the same lines:

```tcl
set ::env(LIB) [dict create]
dict set ::env(LIB) "*_fast_1p32V_m40C" [list "$::env(PDK_ROOT)/$::env(PDK)/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_fast_1p32V_m40C.lib"]
dict set ::env(LIB) "*_slow_1p08V_125C" [list "$::env(PDK_ROOT)/$::env(PDK)/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_slow_1p08V_125C.lib"]
dict set ::env(LIB) "*_typ_1p20V_25C" [list "$::env(PDK_ROOT)/$::env(PDK)/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib"]
```

Yosys, OpenROAD, KLayout, Magic and Netgen come from the LibreLane image.

## How the layout was made

The final layout came from several resumed LibreLane runs, not one push-button run:

1. **Synthesis to routing** used the LibreLane `Chip` flow with a 28.57 ns clock.
2. **Timing repair.** Early runs failed setup in the slow corner. Setup margins of 5 ns (after clock tree synthesis) and 2.5 ns (after global routing) fixed this without RTL changes.
3. **Metal fill.** IHP's default fill left the chip centre below the 25% minimum on Metal2 to Metal4. These scripts in `librelane/fill/` corrected it:
   - `sg13g2_filler_Metal_dense.lym` packs the small fill squares 0.42 µm apart on Metal2 to Metal4.
   - `test_m2.drc` and `merge_m2.py` replace the Metal2 fill in the central 800 × 800 µm.
   - `snap_fill.py` moves the fill onto the 5 nm grid and removes squares that break spacing.
4. **Sign-off** ran on the filled GDS, except LVS, which reads the routed layout before fill. The timing results also exclude the fill.

### Pictures of each stage

**RTL blocks**, drawn by Yosys from the top module:

<img width="800" alt="Block diagram of the RTL top module" src="images/rtl_blocks.png" />

**Synthesized gates.** The full netlist has about 20,000 cells, so this shows only the logic that drives the UART transmit pad:

<img width="800" alt="Synthesized gates that drive the UART transmit pad" src="images/synth_gates.png" />

**Floorplan:** outlines of the die (outer) and the core (inner).

<img width="700" alt="Floorplan with die and core outlines" src="images/floorplan.png" />

**Pad ring and power grid:**

<img width="700" alt="Pad ring and power grid" src="images/Pdn.png" />

**Placement**, zoomed in on the upper part of the core:

<img width="700" alt="Placed standard cells under the power grid" src="images/Placement.png" />

**Detailed routing:**

<img width="700" alt="Chip after detailed routing" src="images/DetailedRouting.png" />

**Final GDS** with metal fill and seal ring, in KLayout. Only the top hierarchy levels are drawn here; the picture at the top of this page shows all of them:

<img width="700" alt="Final GDS with metal fill and seal ring" src="images/Final_GDS.png" />

<details>
<summary>Heat maps</summary>

Colours are relative within each map and don't show temperature.

**Power density**, typical corner:

<img width="700" alt="Power density heat map" src="images/post_sta.png" />

**Pin density:**

<img width="700" alt="Pin density heat map" src="images/pin_density.png" />

**Estimated routing congestion:**

<img width="700" alt="Estimated routing congestion heat map" src="images/Estimated_Congestion.png" />

</details>

<details>
<summary>Terminal output of the checks</summary>

**Synthesized netlist simulation:**

<img width="700" alt="Synthesized netlist simulation passed" src="images/gate_level_simulation/gatelevel_simulation.png" />

**Routed netlist simulation with SDF delays.** The 8 SDF errors in each corner are on analog pads, which the design doesn't use:

<img width="700" alt="Routed netlist simulation passed" src="images/Routed_Netlist%20Simulation/Routed_Netlist.png" />

**Equivalence of the synthesized and routed netlists:**

<img width="700" alt="Routed equivalence check passed" src="images/Equivalence/Routed_Equivalence.png" />

**LibreLane sign-off.** DRC is marked as failed because of the Magic reports explained in [Known issues](#known-issues). KLayout DRC has 0 errors:

<img width="700" alt="LibreLane sign-off summary" src="images/Klayout_Antenna_DRC_LVS/DRC_LVS_Antenna_Klayout.png" />

</details>

### Changes to the standard flow

- LibreLane's `io.tcl` was patched to read the pad timing library of each corner.
- `sg13g2_io.v` was copied and marked as a black box for timing analysis.
- `PDN_HSPACING` was raised from 2.0 to 5.0 µm to meet a recommended power grid spacing.
- `Checker.IllegalOverlap` is off and `GRT_ALLOW_CONGESTION` is on, both as in the template.

### Configuration files

`librelane/config.yaml` is the main configuration. The other files are kept to show the steps in between:

| File | Difference from `config.yaml` |
|---|---|
| `config_run2.yaml` | `PDN_HSPACING` 2.0, no extra setup margins |
| `config_run3.yaml` | Smaller setup margin (2.5 ns), no timing repair after global routing |
| `config_fill.yaml` | Uses Magic instead of KLayout for metal fill |
| `config_fill2.yaml`, `config_fill3.yaml` | Use the fill scripts `fill/filler.py` and `fill/filler2.py` |
| `config_signoff.yaml` | Sign-off settings for the KLayout DRC and density checks |

`filler.py` and `filler2.py` contain the full path of our machine; edit it before use.

## Running the checks

`make reproduce` is the easy way, see [Reproduce the results](#reproduce-the-results). To run a script directly after your own LibreLane run, edit the paths at the top of it. Run them one at a time:

```bash
bash verification/run_gls.sh synth      # synthesized netlist against RTL
bash verification/run_gls.sh routed     # routed netlist with SDF delays against RTL
bash verification/run_equiv.sh rtl      # RTL vs synthesized netlist
bash verification/run_equiv.sh routed   # synthesized vs routed netlist
```

The simulations load a 15-instruction program, start the PWM and timers, send a UART word and check that it comes back. They then compare every output with the RTL in each clock cycle.

What these checks don't cover:

- Icarus Verilog doesn't check setup and hold. Static timing analysis does.
- Icarus Verilog can't load every delay in the routed SDF file. The script writes the wire delays into a simulation copy of the netlist and loads the cell delays with `$sdf_annotate`. Where a cell delay depends on other inputs, the slow corner uses the largest value and the fast corner the smallest. Wires between output pads and chip pins are left out.
- The store queue, data memory and registers have no reset, so gate-level simulation would start them as unknown (`x`). The script replaces the PDK flip-flop model with an equivalent one that starts at a known value: all 0, all 1 and random for the synthesized netlist, and random for the routed netlist.
- In the RTL equivalence check, Yosys re-encodes the RTL state machines as synthesis did, so that step isn't checked. A completed proof would hold from the first reset onwards: the script first proves which register states can't occur after a reset, and then leaves them out.
- The equivalence checks assume both designs start from the same register contents. For the clock, the script only checks that every flip-flop clock traces back to the clock pad with the right polarity, not its timing.

## Known issues

- **RTL equivalence isn't proven.** The Yosys run comparing the RTL with the synthesized netlist stopped after about 15 hours without a result. So this check has neither passed nor shown a mismatch. The two were compared only by simulation with one test program, where the chip outputs matched in all 24,474 cycles.
- **Magic DRC reports 4,683 errors.** All are in the pad area or seal ring, and none are in the core. KLayout reports 0 errors on the same GDS. We have not confirmed each one with IHP.

  | Count | Message | Location |
  |---|---|---|
  | 3,076 | Layer can't abut or overlap between subcells | Pad area, 44 spots |
  | 1,436 | Seal ring diffusion spacing (Seal.b) | Chip edge |
  | 113 | Can't overlap those layers | Pad area |
  | 58 | Seal ring width (Seal.a) | Chip edge |

- **Magic reports 7,393 illegal overlaps** during extraction. All involve `obsm` layers, which are keep-out markers and not real metal. LVS is clean.
- **Slew and fanout:** 8 maximum-slew and 294 maximum-fanout reports remain. In an earlier run, the slew reports were on the unused analog pads.
- The chip has not been fabricated.

## License

Copyright 2026 S Steven Joshua, Aniruddhan S and Annis Fathima.

This project is licensed under the [Apache License 2.0](LICENSE).

Some files come from other Apache-2.0 projects. Any copyright notices in them are kept:

- `src/chip_top.sv` and the files in `librelane/` are based on the LibreLane chip template.
- `librelane/fill/filler.py`, `filler2.py` and the two `.lym` files are changed copies of fill scripts from the IHP Open PDK.
