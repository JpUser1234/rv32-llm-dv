# Makefile: lint, simulators and test programs.
#
# Regressions go through scripts/regress.py (ARCHITECTURE.md 8), which calls
# the targets below. Typical use:
#
#   make lint                                 verilator --lint-only -Wall on rtl/
#   make sim [CONFIG=mul_iter] [BUGS=1] [WAVES=1]
#   make sw                                   every test program and its Spike trace
#   make uvm-hello                            phase 0: UVM, constraints and coverage work
#   make smoke                                regress.py run --suite smoke
#   make clean
#
# The tools installed by scripts/setup.sh in .tools/ are used when present.

SHELL       := bash
.SHELLFLAGS := -eu -o pipefail -c
.DELETE_ON_ERROR:
.SUFFIXES:
MAKEFLAGS   += --no-builtin-rules

BUILD ?= build

# ---------------------------------------------------------------------------
# Tools
# ---------------------------------------------------------------------------
tool = $(if $(wildcard .tools/$(1)/bin/$(1)),$(abspath .tools/$(1)/bin/$(1)),$(1))
VERILATOR ?= $(call tool,verilator)
SPIKE     ?= $(call tool,spike)
PYTHON    ?= python3

# The cross-compiler prefix differs between Arch and Ubuntu (ARCHITECTURE.md 4).
CROSS ?= $(if $(shell command -v riscv64-elf-gcc 2>/dev/null),riscv64-elf-,riscv64-unknown-elf-)
CC      := $(CROSS)gcc
OBJCOPY := $(CROSS)objcopy
OBJDUMP := $(CROSS)objdump
NM      := $(CROSS)nm

# ---------------------------------------------------------------------------
# RTL configurations and simulators
# ---------------------------------------------------------------------------
CONFIGS           := mul_fast mul_iter
FAST_MUL_mul_fast := 1
FAST_MUL_mul_iter := 0

CONFIG ?= mul_fast
BUGS   ?= 0          # 1: build with BUG_INJECT, select the defect with +bug=N
WAVES  ?= 0          # 1: build with FST waveform support (+waves=<file>)

FAST_MUL := $(FAST_MUL_$(CONFIG))
ifeq ($(FAST_MUL),)
  $(error unknown CONFIG '$(CONFIG)', use one of: $(CONFIGS))
endif

SIM_NAME := $(CONFIG)$(if $(filter 1,$(BUGS)),-bugs)$(if $(filter 1,$(WAVES)),-waves)
SIM_DIR  := $(BUILD)/sim/$(SIM_NAME)
SIM      := $(SIM_DIR)/sim

file_list = $(shell sed -e 's://.*$$::' -e '/^[[:space:]]*$$/d' $(1))
RTL_SRCS  := $(call file_list,rtl/rtl.f)
PERF_SRCS := $(call file_list,dv/perf/perf.f)

SIM_FLAGS := --binary --timing --assert -j 0 -Wno-fatal \
             --x-initial unique --x-assign unique --timescale 1ns/1ps \
             -DRVFI \
             $(if $(filter 1,$(BUGS)),-DBUG_INJECT) \
             $(if $(filter 1,$(WAVES)),-DWAVES --trace-fst --trace-structs) \
             -GFAST_MUL=$(FAST_MUL) --top-module tb_perf

# ---------------------------------------------------------------------------
# UVM: the reference build line of ARCHITECTURE.md 4
# ---------------------------------------------------------------------------
UVM       := third_party/uvm-verilator
UVM_FLAGS := --binary --vpi --timing --assert --coverage -j 0 \
             -Wno-fatal --x-initial unique --x-assign unique -CFLAGS "-O0" \
             +incdir+$(UVM)/src dv/common/coverage.vlt \
             $(UVM)/src/uvm_pkg.sv $(UVM)/src/dpi/uvm_dpi.cc
SEED      ?= 1
HELLO_DIR := $(BUILD)/uvm_hello

# ---------------------------------------------------------------------------
# Test programs
# ---------------------------------------------------------------------------
# riscv-tests: skip fence_i (no Zifencei) and ma_data (misaligned accesses),
# as ARCHITECTURE.md 7 says.
RV32UI := simple add addi and andi auipc beq bge bgeu blt bltu bne fence jal jalr \
          lb lbu lh lhu lw ld_st lui or ori sb sh sw st_ld sll slli slt slti sltiu \
          sltu sra srai srl srli sub xor xori
RV32UM := div divu mul mulh mulhsu mulhu rem remu

DIRECTED   := fwd_distance load_use branch_flush byte_lanes jump_link uart perf_costs
TRAP_KINDS := illegal illegal_op csr fence_i ecall ebreak \
              load_misaligned load_half_misaligned store_misaligned store_half_misaligned \
              jal_misaligned branch_misaligned jalr_misaligned

TRAP_TESTS  := $(addprefix directed/traps_,$(TRAP_KINDS))
TRACE_TESTS := $(addprefix directed/,$(DIRECTED)) \
               $(addprefix rv32ui/,$(RV32UI)) $(addprefix rv32um/,$(RV32UM))
TESTS       := $(TRACE_TESTS) $(TRAP_TESTS)

SW      := $(BUILD)/sw
SW_DEPS := sw/common/link.ld sw/riscv_test_env/riscv_test.h
SW_INC  := -I sw/riscv_test_env -I sw/directed -I third_party/riscv-tests/isa/macros/scalar
SW_FLAGS := -march=rv32im -mabi=ilp32 -static -nostdlib -nostartfiles \
            -T sw/common/link.ld -Wl,--no-warn-rwx-segments $(SW_INC)

SPIKE_FLAGS   := --isa=rv32im -m0x80000000:0x100000
SPIKE_TIMEOUT := 120

SW_OUTPUTS := $(foreach t,$(TESTS),$(SW)/$(t).hex $(SW)/$(t).tohost $(SW)/$(t).dump) \
              $(foreach t,$(TRACE_TESTS),$(SW)/$(t).trace) \
              $(foreach t,$(TRAP_TESTS),$(SW)/$(t).trap_pc)

# ---------------------------------------------------------------------------
# Targets
# ---------------------------------------------------------------------------
.PHONY: help lint sim sw smoke uvm-hello clean

help:
	@sed -n '3,13p' Makefile | sed 's/^# \{0,1\}//'

# verilator --lint-only -Wall on rtl/, in every configuration (AGENTS.md rule 6)
lint:
	@for defs in "" "-DRVFI" "-DRVFI -DBUG_INJECT"; do \
	  for fm in 1 0; do \
	    echo "lint: defines [$$defs] FAST_MUL=$$fm"; \
	    $(VERILATOR) --lint-only -Wall $$defs -GFAST_MUL=$$fm --top-module rv32_core -f rtl/rtl.f; \
	  done; \
	done
	@echo "lint: clean"

sim: $(SIM)

$(SIM): $(RTL_SRCS) $(PERF_SRCS) rtl/rtl.f dv/perf/perf.f Makefile
	@mkdir -p $(SIM_DIR)
	@echo "verilator: building $(SIM_NAME) (log in $(SIM_DIR)/build.log)"
	@$(VERILATOR) $(SIM_FLAGS) -f rtl/rtl.f -f dv/perf/perf.f \
	  --Mdir $(SIM_DIR)/obj -o ../sim > $(SIM_DIR)/build.log 2>&1 \
	  || { tail -n 40 $(SIM_DIR)/build.log; exit 1; }

sw: $(SW_OUTPUTS)

# Phase 0 bring-up test. A UVM run passes only if it exits normally, the
# summary shows UVM_ERROR : 0 and UVM_FATAL : 0, and the log has TEST PASSED
# (ARCHITECTURE.md 8): the simulator exits with 0 even when there are errors.
uvm-hello: $(HELLO_DIR)/sim
	@cd $(HELLO_DIR) && { ./sim +verilator+seed+$(SEED) > sim.log 2>&1 && rc=0 || rc=$$?; echo "exit code $$rc" >> sim.log; }
	@grep -E 'HELLO|^UVM_(ERROR|FATAL) :|^TEST|^exit code' $(HELLO_DIR)/sim.log
	@if grep -q '^exit code 0$$' $(HELLO_DIR)/sim.log \
	    && grep -Eq '^UVM_ERROR : +0$$' $(HELLO_DIR)/sim.log \
	    && grep -Eq '^UVM_FATAL : +0$$' $(HELLO_DIR)/sim.log \
	    && grep -q '^TEST PASSED' $(HELLO_DIR)/sim.log; then \
	  echo "uvm-hello: passed"; \
	else \
	  echo "uvm-hello: FAILED, see $(HELLO_DIR)/sim.log"; exit 1; \
	fi

$(HELLO_DIR)/sim: dv/common/uvm_hello.sv dv/common/coverage.vlt
	@mkdir -p $(HELLO_DIR)
	@echo "verilator: building the UVM hello-world (log in $(HELLO_DIR)/build.log)"
	@$(VERILATOR) $(UVM_FLAGS) dv/common/uvm_hello.sv --top-module tb_uvm_hello \
	  --Mdir $(HELLO_DIR)/obj -o ../sim > $(HELLO_DIR)/build.log 2>&1 \
	  || { tail -n 40 $(HELLO_DIR)/build.log; exit 1; }

smoke:
	$(PYTHON) scripts/regress.py run --suite smoke

# make -s print-TESTS prints the value of TESTS; regress.py reads its lists here.
print-%:
	@echo $($*)

clean:
	rm -rf $(BUILD)

# ---------------------------------------------------------------------------
# Program build rules
# ---------------------------------------------------------------------------
$(SW)/directed/traps_%.elf: sw/directed/traps.S sw/directed/directed.h $(SW_DEPS)
	@mkdir -p $(@D)
	$(CC) $(SW_FLAGS) -DTRAP_$* $< -o $@

$(SW)/directed/%.elf: sw/directed/%.S sw/directed/directed.h $(SW_DEPS)
	@mkdir -p $(@D)
	$(CC) $(SW_FLAGS) $< -o $@

$(SW)/rv32ui/%.elf: third_party/riscv-tests/isa/rv32ui/%.S $(SW_DEPS)
	@mkdir -p $(@D)
	$(CC) $(SW_FLAGS) $< -o $@

$(SW)/rv32um/%.elf: third_party/riscv-tests/isa/rv32um/%.S $(SW_DEPS)
	@mkdir -p $(@D)
	$(CC) $(SW_FLAGS) $< -o $@

# Memory image for the harness: "@address" lines and bytes.
%.hex: %.elf
	$(OBJCOPY) -O verilog $< $@

%.dump: %.elf
	$(OBJDUMP) -d -M no-aliases,numeric $< > $@

# The runner reads the address of tohost from the ELF (ARCHITECTURE.md 5.2).
%.tohost: %.elf
	$(NM) $< | awk '$$3 == "tohost" { print $$1 }' > $@
	@test -s $@ || { echo "no tohost symbol in $<"; exit 1; }

%.trap_pc: %.elf
	$(NM) $< | awk '$$3 == "expected_trap" { print $$1 }' > $@
	@test -s $@ || { echo "no expected_trap symbol in $<"; exit 1; }

# Reference run. Spike's exit code is nonzero if the program fails on Spike.
%.spike.log: %.elf
	timeout $(SPIKE_TIMEOUT) $(SPIKE) $(SPIKE_FLAGS) --log-commits --log=$@ $< > $*.spike.out

%.trace: %.spike.log %.tohost scripts/spike2trace.py
	$(PYTHON) scripts/spike2trace.py --tohost $$(cat $*.tohost) $< -o $@

# Keep the ELF files and Spike logs that the rules above make on the way.
.SECONDARY:
