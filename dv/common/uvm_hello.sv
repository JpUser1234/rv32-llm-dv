// uvm_hello: phase 0 bring-up check (ARCHITECTURE.md 10).
//
// One randomize() with constraints, which Verilator solves through Z3 at run
// time, and one covergroup, built with the reference build line of
// ARCHITECTURE.md 4. If this runs, the UVM toolchain works.
//
// Pass, as for every UVM run (ARCHITECTURE.md 8): the summary shows
// UVM_ERROR : 0 and UVM_FATAL : 0 and the log contains TEST PASSED. The
// simulator exits with code 0 even when there are errors.

`include "uvm_macros.svh"

package uvm_hello_pkg;
  import uvm_pkg::*;

  class hello_item extends uvm_sequence_item;
    rand int unsigned a;
    rand int unsigned b;

    constraint c_range { a < 16; b < 16; }
    constraint c_sum   { a + b == 10; a > b; }

    `uvm_object_utils(hello_item)

    function new(string name = "hello_item");
      super.new(name);
    endfunction
  endclass

  class hello_test extends uvm_test;
    `uvm_component_utils(hello_test)

    covergroup cg_a with function sample(int unsigned a);
      cp_a: coverpoint a {
        bins low  = {[0:7]};
        bins high = {[8:15]};
      }
    endgroup

    function new(string name, uvm_component parent);
      super.new(name, parent);
      cg_a = new();
    endfunction

    task run_phase(uvm_phase phase);
      hello_item item;
      phase.raise_objection(this);
      item = hello_item::type_id::create("item");
      if (!item.randomize()) begin
        `uvm_error("HELLO", "randomize() failed")
      end else if (item.a + item.b != 10 || item.a <= item.b || item.a >= 16) begin
        `uvm_error("HELLO", $sformatf("constraints violated: a=%0d b=%0d", item.a, item.b))
      end else begin
        `uvm_info("HELLO", $sformatf("randomized a=%0d b=%0d", item.a, item.b), UVM_LOW)
      end
      cg_a.sample(item.a);
      phase.drop_objection(this);
    endtask

    function void report_phase(uvm_phase phase);
      uvm_report_server rs = uvm_report_server::get_server();
      if (rs.get_severity_count(UVM_ERROR) == 0 && rs.get_severity_count(UVM_FATAL) == 0)
        $display("TEST PASSED");
      else
        $display("TEST FAILED");
    endfunction
  endclass
endpackage

module tb_uvm_hello;
  import uvm_pkg::*;
  import uvm_hello_pkg::*;

  initial run_test("hello_test");
endmodule
