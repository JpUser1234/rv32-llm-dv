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
#   make llm                                  language model: unit tests, quality, host = Spike
#   make llm-sw                               its programs for regress.py --suite llm
#   make clean
#
# The tools and the model installed by scripts/setup.sh in .tools/ are used.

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
.PHONY: help lint sim sw smoke uvm-hello clean llm llm-unit llm-quality llm-exact llm-mix llm-report llm-sw

help:
	@sed -n '3,15p' Makefile | sed 's/^# \{0,1\}//'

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

# ---------------------------------------------------------------------------
# Language model (ARCHITECTURE.md 9)
# ---------------------------------------------------------------------------
# scripts/setup.sh installs the model; scripts/export_model.py turns it into
# the int8 image that sw/llm/llm.c links in. One engine source, two builds:
# the host (gcc) and the core (rv32im, soft-float), both with
# -ffp-contract=off and no fast-math, so they compute the same bits.
#
#   make llm-unit      host unit tests of the engine (exp, sqrt, kernels, image)
#   make llm-quality   int8 host build against llama2.c's float run.c (step 1)
#   make llm-exact     host and Spike print the same text and logit hash (step 2)
#   make llm           all three
#   make llm-mix       instruction mix and profile by function, counted by Spike
#   make llm-report    tables for docs/results.md from the 256-position RTL runs
#   make llm-sw        programs for regress.py --suite llm (RTL, steps 2 and 3)
#
# Builds: `short` runs LLM_POSITIONS_short positions, `full` the whole
# 256-token context.
MODEL_DIR    := .tools/model/stories260K
MODEL_CKPT   := $(MODEL_DIR)/stories260K.bin
MODEL_TOK    := $(MODEL_DIR)/tok512.bin
LLM          := $(BUILD)/llm
LLM_IMAGE    := $(LLM)/model.bin
LLM_PROMPT   := Once upon a time
HOST_CC      ?= gcc

LLM_POSITIONS_short := 8
LLM_POSITIONS_full  := 256
LLM_BUILDS          := short full

LLM_CFLAGS  := -O2 -std=c11 -ffp-contract=off -fno-strict-aliasing \
               -Wall -Wextra -Wdouble-promotion -Werror
LLM_DEFS     = -DLLM_POSITIONS=$(LLM_POSITIONS_$*) -DMODEL_BLOB='"$(abspath $(LLM_IMAGE))"'
LLM_RV_FLAGS := -march=rv32im -mabi=ilp32 -static -nostdlib -nostartfiles \
                -T sw/common/link.ld -Wl,--no-warn-rwx-segments
LLM_SRCS     := sw/llm/llm.c sw/llm/model_blob.S

# The lockstep check compares this many instructions with Spike (step 3).
LLM_LOCKSTEP_INSTR := 100000
LLM_SPIKE_TIMEOUT  := 1800

$(MODEL_CKPT) $(MODEL_TOK):
	@echo "missing $@: install the model with scripts/setup.sh --model"; exit 1

$(LLM_IMAGE): $(MODEL_CKPT) $(MODEL_TOK) scripts/export_model.py
	$(PYTHON) scripts/export_model.py --model $(MODEL_CKPT) --tokenizer $(MODEL_TOK) \
	  --seq-len 256 -o $@

$(LLM)/runtime.o: sw/common/runtime.c
	@mkdir -p $(@D)
	$(CC) -O2 -march=rv32im -mabi=ilp32 -fno-builtin -fno-tree-loop-distribute-patterns \
	  -Wall -Wextra -Werror -c $< -o $@

$(LLM)/%/llm.elf: $(LLM_SRCS) $(LLM_IMAGE) $(LLM)/runtime.o sw/common/crt0.S sw/common/link.ld
	@mkdir -p $(@D)
	$(CC) $(LLM_CFLAGS) $(LLM_RV_FLAGS) $(LLM_DEFS) sw/common/crt0.S $(LLM_SRCS) \
	  $(LLM)/runtime.o -lgcc -Wl,-Map,$(@D)/llm.map -o $@

$(LLM)/%/llm_host: $(LLM_SRCS) $(LLM_IMAGE)
	@mkdir -p $(@D)
	$(HOST_CC) $(LLM_CFLAGS) $(LLM_DEFS) $(LLM_SRCS) -o $@

$(LLM)/%/host.out: $(LLM)/%/llm_host
	$< > $@

$(LLM)/%/spike.out: $(LLM)/%/llm.elf
	timeout $(LLM_SPIKE_TIMEOUT) $(SPIKE) $(SPIKE_FLAGS) $< > $@

$(LLM)/test_llm: sw/llm/test_llm.c $(LLM_SRCS) $(LLM_IMAGE)
	@mkdir -p $(@D)
	$(HOST_CC) -O2 -std=c11 -ffp-contract=off -fno-strict-aliasing -Wall -Wextra -Werror \
	  -DMODEL_BLOB='"$(abspath $(LLM_IMAGE))"' sw/llm/test_llm.c sw/llm/model_blob.S -lm -o $@

$(LLM)/ref_float: sw/llm/ref_float.c third_party/llama2.c/run.c
	@mkdir -p $(@D)
	$(HOST_CC) -O2 -I third_party/llama2.c $< -lm -o $@

$(LLM)/run: third_party/llama2.c/run.c
	@mkdir -p $(@D)
	$(HOST_CC) -O2 $< -lm -o $@

llm-unit: $(LLM)/test_llm
	$< $(MODEL_CKPT)

llm-quality: $(LLM)/ref_float $(LLM)/run $(LLM)/full/llm_host $(MODEL_CKPT) $(MODEL_TOK)
	$(PYTHON) scripts/llm_quality.py --ref $(LLM)/ref_float --run $(LLM)/run \
	  --engine $(LLM)/full/llm_host --model $(MODEL_CKPT) --tokenizer $(MODEL_TOK) \
	  --prompt "$(LLM_PROMPT)" --positions $(LLM_POSITIONS_full) --out $(LLM)/quality

llm-exact: $(foreach b,$(LLM_BUILDS),$(LLM)/$(b)/host.out $(LLM)/$(b)/spike.out)
	@for b in $(LLM_BUILDS); do \
	  if cmp -s $(LLM)/$$b/host.out $(LLM)/$$b/spike.out; then \
	    echo "llm-exact: $$b: host and Spike agree: $$(tail -n 1 $(LLM)/$$b/host.out)"; \
	  else \
	    echo "llm-exact: $$b: host and Spike DIFFER"; diff $(LLM)/$$b/host.out $(LLM)/$$b/spike.out | head -n 20; exit 1; \
	  fi; \
	done

llm: llm-unit llm-quality llm-exact

$(LLM)/%/mix.txt: $(LLM)/%/llm.elf scripts/insn_mix.py
	timeout $(LLM_SPIKE_TIMEOUT) $(SPIKE) $(SPIKE_FLAGS) -g $< > /dev/null 2> $(@D)/spike.hist
	$(OBJDUMP) -d $< > $(@D)/llm.dump
	$(PYTHON) scripts/insn_mix.py --hist $(@D)/spike.hist --dump $(@D)/llm.dump > $@

llm-mix: $(foreach b,$(LLM_BUILDS),$(LLM)/$(b)/mix.txt)
	@for b in $(LLM_BUILDS); do echo "== $$b"; cat $(LLM)/$$b/mix.txt; done

# LLM_RESULTS: regress.py results of `--suite llm --test llm/full`; for each
# configuration the last file with a passing run wins.
LLM_RESULTS ?= $(BUILD)/results-llm-full.jsonl
llm-report: $(LLM)/full/mix.txt
	$(PYTHON) scripts/llm_report.py --results $(LLM_RESULTS) --mix $<

# Programs for regress.py --suite llm, next to the other tests in build/sw/.
# Sidecar files tell regress.py how to run each one:
#   .expected  the UART output must equal this file (the host build's output)
#   .trace     compare with Spike (for lockstep: the first instructions only)
#   .plusargs  extra plusargs; .timeout  wall-clock limit in seconds
LLM_TESTS := llm/short llm/lockstep llm/full
LLM_PLUSARGS_short    := +max_cycles=2000000000 +step_marker=1
LLM_PLUSARGS_full     := +max_cycles=50000000000 +step_marker=1
LLM_PLUSARGS_lockstep := +max_instr=$(LLM_LOCKSTEP_INSTR)
LLM_TIMEOUT_short     := 3600
LLM_TIMEOUT_full      := 43200
LLM_TIMEOUT_lockstep  := 1800

llm-sw: $(foreach t,$(LLM_TESTS),$(SW)/$(t).hex $(SW)/$(t).tohost $(SW)/$(t).dump \
          $(SW)/$(t).plusargs $(SW)/$(t).timeout) \
        $(SW)/llm/short.expected $(SW)/llm/full.expected $(SW)/llm/lockstep.trace

$(SW)/llm/short.elf: $(LLM)/short/llm.elf
	@mkdir -p $(@D); cp $< $@
$(SW)/llm/full.elf $(SW)/llm/lockstep.elf: $(LLM)/full/llm.elf
	@mkdir -p $(@D); cp $< $@
$(SW)/llm/%.expected: $(LLM)/%/host.out
	@mkdir -p $(@D); cp $< $@

$(SW)/llm/%.plusargs: $(SW)/llm/%.elf
	echo "+stack_limit=$$($(NM) $< | awk '$$3 == "_end" { print $$1 }') $(LLM_PLUSARGS_$*)" > $@

$(SW)/llm/%.timeout:
	@mkdir -p $(@D); echo $(LLM_TIMEOUT_$*) > $@

# Spike stops after the boot ROM (5 instructions) and the prefix, plus a margin.
$(SW)/llm/lockstep.trace: $(SW)/llm/lockstep.elf $(SW)/llm/lockstep.tohost scripts/spike2trace.py
	timeout $(SPIKE_TIMEOUT) $(SPIKE) $(SPIKE_FLAGS) --log-commits \
	  --instructions=$$(( $(LLM_LOCKSTEP_INSTR) + 100 )) --log=$(SW)/llm/lockstep.spike.log $< > /dev/null
	$(PYTHON) scripts/spike2trace.py --tohost $$(cat $(SW)/llm/lockstep.tohost) \
	  --max-records $(LLM_LOCKSTEP_INSTR) $(SW)/llm/lockstep.spike.log -o $@

# Keep the ELF files and Spike logs that the rules above make on the way.
.SECONDARY:
