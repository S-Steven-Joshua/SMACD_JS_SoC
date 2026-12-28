# JS-SoC

JS-SoC is a small 32-bit RISC-V microcontroller, taken from SystemVerilog to GDSII with open-source tools and the open IHP SG13G2 130 nm PDK. The processor never stalls for a peripheral: stores go into a queue, and received UART words land in a mailbox.

**Authors:** S Steven Joshua, Aniruddhan S, Dr Annis Fathima

![Routed layout](<img width="1000" height="1000" alt="layout" src="https://github.com/user-attachments/assets/e7c1daf3-569f-4580-b653-4245ae955887" />)

*Routed layout with pad ring, before seal ring and metal fill.*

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
| Setup and hold, 3 corners | OpenROAD | 0 violations |
| Antenna | OpenROAD, KLayout | 0 |
| Metal density, final GDS | KLayout | 0 errors |
| DRC, final GDS | KLayout, IHP rules | **0 errors** |
| LVS, routed layout | Magic, Netgen | **0 errors** |
| Magic DRC, final GDS | Magic | 4,683 reports, see [Known issues](#known-issues) |
| Synthesized netlist simulation | Icarus Verilog | **TODO** |
| Routed netlist simulation with SDF | Icarus Verilog | **TODO** |
| Equivalence: RTL vs synthesized netlist | Yosys | **TODO** |
| Equivalence: synthesized vs routed netlist | Yosys | **TODO** |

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
| `verification/` | `chip_tb.v`, `run_gls.sh`, `run_equiv.sh` |
| `librelane/` | Flow configuration, constraints, power grid and `fill/` scripts |
| `reports/` | DRC, LVS, antenna, density, timing and simulation reports |
| `gds/` | Final `chip_top.gds` |
| `images/` | Layout and simulation screenshots |

## Tools

| Tool | Version |
|---|---|
| LibreLane | 3.0.11, `ghcr.io/librelane/librelane:3.0.11` |
| Flow template | [ihp-sg13g2-librelane-template](https://github.com/IHP-GmbH/ihp-sg13g2-librelane-template) |
| IHP SG13G2 PDK | **TODO: commit** |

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

### Changes to the standard flow

- LibreLane's `io.tcl` was patched to read the pad timing library of each corner.
- `sg13g2_io.v` was copied and marked as a black box for timing analysis.
- `PDN_HSPACING` was raised from 2.0 to 5.0 µm to meet a recommended power grid spacing.
- `Checker.IllegalOverlap` is off and `GRT_ALLOW_CONGESTION` is on, both as in the template.

## Running the checks

The scripts expect the folder names used on our machine; edit the paths at the top of each one. Run them one at a time:

```bash
bash verification/run_gls.sh synth      # synthesized netlist against RTL
bash verification/run_gls.sh routed     # routed netlist with SDF delays against RTL
bash verification/run_equiv.sh rtl      # RTL vs synthesized netlist
bash verification/run_equiv.sh routed   # synthesized vs routed netlist
```

The simulations load a 15-instruction program, start the PWM and timers, send a UART word and check that it comes back. They then compare every output with the RTL in each clock cycle.

What these checks don't cover:

- Icarus Verilog doesn't check setup and hold. Static timing analysis does.
- In the RTL equivalence check, Yosys re-encodes the RTL state machines as synthesis did, so that step isn't checked.
- The equivalence checks don't cover the clock tree.

## Known issues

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

**TODO: add a LICENSE file, for example Apache-2.0.**
